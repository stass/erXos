/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/core/bcm2711_pins.h"
#include "erx/hw/bcm2711_gpio.h"
#include "erx/mmio.h"
#include "liberx/backend/fiasco/bcm2711_pins.h"
#include "liberx/backend/fiasco/vm_device_impl.h"

/* PUP_PDN0 to PUP_PDN3's accessors and GPFSEL0 to GPFSEL5's, in register order. */
static bool (*const pull_readers[ERX_BCM2711_PINS_PULL_REGISTERS])(erx_mmio_t, uint32_t *) = {
	erx_bcm2711_gpio_pup_pdn0_read, erx_bcm2711_gpio_pup_pdn1_read, erx_bcm2711_gpio_pup_pdn2_read,
	erx_bcm2711_gpio_pup_pdn3_read,
};
static bool (*const pull_writers[ERX_BCM2711_PINS_PULL_REGISTERS])(erx_mmio_t, uint32_t) = {
	erx_bcm2711_gpio_pup_pdn0_write, erx_bcm2711_gpio_pup_pdn1_write, erx_bcm2711_gpio_pup_pdn2_write,
	erx_bcm2711_gpio_pup_pdn3_write,
};
static bool (*const fsel_readers[ERX_BCM2711_PINS_FSEL_REGISTERS])(erx_mmio_t, uint32_t *) = {
	erx_bcm2711_gpio_gpfsel0_read, erx_bcm2711_gpio_gpfsel1_read, erx_bcm2711_gpio_gpfsel2_read,
	erx_bcm2711_gpio_gpfsel3_read, erx_bcm2711_gpio_gpfsel4_read, erx_bcm2711_gpio_gpfsel5_read,
};
static bool (*const fsel_writers[ERX_BCM2711_PINS_FSEL_REGISTERS])(erx_mmio_t, uint32_t) = {
	erx_bcm2711_gpio_gpfsel0_write, erx_bcm2711_gpio_gpfsel1_write, erx_bcm2711_gpio_gpfsel2_write,
	erx_bcm2711_gpio_gpfsel3_write, erx_bcm2711_gpio_gpfsel4_write, erx_bcm2711_gpio_gpfsel5_write,
};

/* Reads the ten words; false when a register lies past the window. A read changes nothing. */
static bool
words_read(erx_mmio_t device, erx_bcm2711_pins_words_t *words)
{
	for (uint32_t reg = 0; reg < ERX_BCM2711_PINS_PULL_REGISTERS; reg++)
		if (!pull_readers[reg](device, &words->pull[reg]))
			return (false);
	for (uint32_t reg = 0; reg < ERX_BCM2711_PINS_FSEL_REGISTERS; reg++)
		if (!fsel_readers[reg](device, &words->fsel[reg]))
			return (false);
	return (true);
}

/*
 * Only the words the plan changes are written, the pulls before the functions, so a pin
 * takes its pull before its new function drives it, and a register whose fields no row names
 * is never written at all. A generated write refuses only a register past the window or a
 * word with reserved bits set: the reads proved every register lies in the window, and the
 * plan clears the reserved bits of each word it changes, so every write is taken.
 */
erx_fiasco_board_pins_t
erx_fiasco_bcm2711_pins_apply(erx_mmio_t device, const erx_mf_pin_t *rows, size_t count)
{
	erx_bcm2711_pins_words_t read, planned, after;

	if (!words_read(device, &read))
		return (ERX_FIASCO_BOARD_PINS_REFUSED);
	planned = read;
	if (!erx_bcm2711_pins_plan(rows, count, &planned))
		return (ERX_FIASCO_BOARD_PINS_REFUSED);
	for (uint32_t reg = 0; reg < ERX_BCM2711_PINS_PULL_REGISTERS; reg++)
		if (planned.pull[reg] != read.pull[reg])
			(void)pull_writers[reg](device, planned.pull[reg]);
	for (uint32_t reg = 0; reg < ERX_BCM2711_PINS_FSEL_REGISTERS; reg++)
		if (planned.fsel[reg] != read.fsel[reg])
			(void)fsel_writers[reg](device, planned.fsel[reg]);
	if (!words_read(device, &after))
		return (ERX_FIASCO_BOARD_PINS_MISMATCH);
	for (uint32_t reg = 0; reg < ERX_BCM2711_PINS_PULL_REGISTERS; reg++)
		if (after.pull[reg] != planned.pull[reg])
			return (ERX_FIASCO_BOARD_PINS_MISMATCH);
	for (uint32_t reg = 0; reg < ERX_BCM2711_PINS_FSEL_REGISTERS; reg++)
		if (after.fsel[reg] != planned.fsel[reg])
			return (ERX_FIASCO_BOARD_PINS_MISMATCH);
	return (ERX_FIASCO_BOARD_PINS_SET);
}

/*
 * The shim reaches the SVD's block placed at the window's base, past the 0xb4 bytes the
 * board's tree states (docs/design-shared-devices.md, "Pages inside a domain"): the build
 * proves the block lies within the window's pages and meets no other device's range
 * (tools/lib/erx/device_reach.rb). The root maps the window's first page alone, so a block
 * that would run past it is refused.
 */
erx_fiasco_board_pins_t
erx_fiasco_bcm2711_pins_set(erx_dt_window_t window, const erx_mf_pin_t *rows, size_t count)
{
	const uint64_t offset = window.base & (ERX_PAGE_SIZE - 1);
	erx_mmio_t device;
	uintptr_t page;

	if (offset + ERX_BCM2711_GPIO_BLOCK_SIZE > ERX_PAGE_SIZE ||
	    erx_fiasco_vm_device_page(window.base - offset, &page) != ERX_OK)
		return (ERX_FIASCO_BOARD_PINS_REFUSED);
	device.base = (volatile uint8_t *)(page + offset);
	device.length = ERX_BCM2711_GPIO_BLOCK_SIZE;
	return (erx_fiasco_bcm2711_pins_apply(device, rows, count));
}
