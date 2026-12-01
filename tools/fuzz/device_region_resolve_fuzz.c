/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The device NIF's resolution of a register layout (erx_device_resolve in
 * otp/erts/emulator/nifs/erxos/erx_device_core.h) over a virtio-pci peripheral's table, whose
 * clusters are placed at the regions a PCIe function's record gives (docs/design-virtio-pci.md,
 * "Placing the clusters"), against random placements: each window's bytes, each region's BAR,
 * offset and length, and the MSI-X table's span. The input is read through a cursor, zero past
 * its end: the peripheral (a byte, of the three virtio-pci ones), the fixed registers' window
 * and the table's (a byte each, a BAR index), each window's bytes (a u32 each), each region by
 * pcie_virtio_cfg value from 1 (a u8 BAR, then u32 offset, length and stride; the resolve does
 * not use the stride), the table's offset (u32) and bytes (u16), then the answer to each read
 * the resolve asks for, of its width. The virtio-pci tables have no register a base or a list
 * is read from, so a resolve over them asks for none; the answers are there for one that would.
 *
 * Inputs the NIF never resolves are dropped, as spec_fits and bind_msix in erx_device.c drop
 * them: every BAR index is below ERX_DEVICE_WINDOWS_MAX by the modulus, and a virtio-pci open
 * has an MSI-X table that its window holds. The harness then checks that every read lies inside
 * the fixed registers' window, aligned, within the sources and ERX_DEVICE_LIST_ENTRIES_MAX list
 * entries, and that when the resolution is done, every element of every register lies wholly
 * inside its window, aligned, inside its region and in its region's BAR for a cluster placed
 * at one, apart from the table, and apart from every element of another place in its window.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "erx_device_core.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

/* The input, read forward; a field past its end reads as zero. */
typedef struct cursor {
	const uint8_t	*data;
	size_t		size;
	size_t		at;
} cursor_t;

static uint64_t
take(cursor_t *cursor, unsigned bytes)
{
	uint64_t value = 0;

	for (unsigned byte = 0; byte < bytes; byte++, cursor->at++)
		if (cursor->at < cursor->size)
			value |= (uint64_t)cursor->data[cursor->at] << (8 * byte);
	return (value);
}

static uint8_t
take_bar(cursor_t *cursor)
{
	return ((uint8_t)(take(cursor, 1) % ERX_DEVICE_WINDOWS_MAX));
}

/* The windows and the table as the input places them, false for a table the NIF would refuse. */
static bool
read_windows(cursor_t *input, erx_device_windows_t *windows)
{
	*windows = (erx_device_windows_t){ 0 };
	windows->fixed = take_bar(input);
	windows->kept_window = take_bar(input);
	for (uint32_t index = 0; index < ERX_DEVICE_WINDOWS_MAX; index++)
		windows->size[index] = take(input, 4);
	for (uint32_t value = 1; value < ERX_DEVICE_REGIONS; value++) {
		erx_pcie_region_t *const region = &windows->region[value];

		region->bar = take_bar(input);
		region->offset = (uint32_t)take(input, 4);
		region->length = (uint32_t)take(input, 4);
		region->stride = (uint32_t)take(input, 4);
	}
	windows->kept = take(input, 4);
	windows->kept_bytes = take(input, 2);
	return (windows->kept_bytes != 0 && windows->kept_bytes <= windows->size[windows->kept_window] &&
	    windows->kept <= windows->size[windows->kept_window] - windows->kept_bytes);
}

static void
check(bool condition)
{
	if (!condition)
		abort();
}

/* The place an element is in, as the resolve keeps places apart: 0 for the fixed registers. */
static uint32_t
place_of(const erx_device_peripheral_t *peripheral, const erx_device_register_t *reg, uint32_t at)
{
	const erx_device_base_t *cluster;

	if (reg->base == 0)
		return (0);
	cluster = &peripheral->bases[reg->base - 1];
	return (1 + cluster->first + (cluster->instances > 1 ? at : 0));
}

/* Whether element `at` of register `index` shares a byte with an element of another place in its window. */
static bool
overlaps_another_place(const erx_device_peripheral_t *peripheral, const erx_device_layout_t *layout,
    uint32_t index, uint32_t at)
{
	const erx_device_register_t *const reg = &peripheral->registers[index];
	const uint8_t window = erx_device_layout_window(peripheral, layout, reg);
	uint64_t first, other_first;

	check(erx_device_layout_offset(peripheral, layout, reg, reg->count > 1, at, &first));
	for (uint32_t other = 0; other < peripheral->register_count; other++) {
		const erx_device_register_t *const them = &peripheral->registers[other];

		if (erx_device_layout_window(peripheral, layout, them) != window)
			continue;
		for (uint32_t element = 0; element < layout->elements[other]; element++) {
			check(erx_device_layout_offset(peripheral, layout, them, them->count > 1, element, &other_first));
			if (place_of(peripheral, them, element) != place_of(peripheral, reg, at) &&
			    first < other_first + them->width / 8u && other_first < first + reg->width / 8u)
				return (true);
		}
	}
	return (false);
}

/*
 * Every element of every register where the layout puts it: inside its window, aligned, in its
 * region's BAR and inside the region for a cluster placed at one, apart from the kept table and
 * from every other place, and nothing past the count.
 */
static void
check_layout(const erx_device_peripheral_t *peripheral, const erx_device_layout_t *layout,
    const erx_device_windows_t *windows)
{
	uint64_t offset;

	for (uint32_t index = 0; index < peripheral->register_count; index++) {
		const erx_device_register_t *const reg = &peripheral->registers[index];
		const erx_device_base_t *const cluster = reg->base != 0 ? &peripheral->bases[reg->base - 1] : NULL;
		const erx_pcie_region_t *const region = cluster != NULL && cluster->region != 0 ?
		    &windows->region[cluster->region] : NULL;
		const uint8_t window = erx_device_layout_window(peripheral, layout, reg);
		const uint64_t bytes = reg->width / 8u;
		const uint32_t elements = layout->elements[index];

		check(elements <= reg->count && window < ERX_DEVICE_WINDOWS_MAX);
		check(region == NULL || (region->length != 0 && window == region->bar));
		for (uint32_t at = 0; at < elements; at++) {
			check(erx_device_layout_offset(peripheral, layout, reg, reg->count > 1, at, &offset));
			check(offset % bytes == 0 && offset <= windows->size[window] &&
			    bytes <= windows->size[window] - offset);
			check(region == NULL || (offset >= region->offset &&
			    offset + bytes <= (uint64_t)region->offset + region->length));
			check(window != windows->kept_window || offset + bytes <= windows->kept ||
			    offset >= windows->kept + windows->kept_bytes);
			check(!overlaps_another_place(peripheral, layout, index, at));
		}
		check(!erx_device_layout_offset(peripheral, layout, reg, reg->count > 1, elements, &offset));
	}
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	static const char *const names[] = { "virtio_pci", "virtio_pci_blk", "virtio_pci_net" };
	cursor_t input = { .data = data, .size = size };
	const char *const name = names[take(&input, 1) % (sizeof(names) / sizeof(names[0]))];
	const erx_device_peripheral_t *const peripheral = erx_device_peripheral_find(name, strlen(name));
	erx_device_windows_t windows;
	erx_device_layout_t layout;
	erx_device_resolve_t step;
	uint32_t reads = 0;

	check(peripheral != NULL);
	if (!read_windows(&input, &windows))
		return (0);
	erx_device_resolve_begin(peripheral, &windows, &layout, &step);
	while (step.op == ERX_DEVICE_RESOLVE_READ) {
		check(++reads <= peripheral->register_count + ERX_DEVICE_LIST_ENTRIES_MAX);
		check(step.offset % (step.width / 8u) == 0 && step.offset <= windows.size[windows.fixed] &&
		    step.width / 8u <= windows.size[windows.fixed] - step.offset);
		erx_device_resolve_step(peripheral, &layout, &step, take(&input, step.width / 8u));
	}
	check(step.op == ERX_DEVICE_RESOLVE_DONE || step.op == ERX_DEVICE_RESOLVE_REFUSED);
	if (step.op == ERX_DEVICE_RESOLVE_DONE)
		check_layout(peripheral, &layout, &windows);
	return (0);
}
