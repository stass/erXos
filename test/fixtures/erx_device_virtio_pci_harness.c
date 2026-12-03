/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * Virtio's negotiation and doorbell over a PCIe function (test/host/erx_device_queue_test.rb;
 * docs/design-virtio-pci.md, "The transport seam in the NIF"): a virtio-pci block device opened
 * as the hosted stand-in, whose model plays the common region's selector-indexed fields, and
 * whose register accesses come here through the access functions test/fixtures/device_model
 * gives erx_device.c, so every access is logged and two of the device's answers can be
 * replaced. The negotiation writes the MSI-X table and pauses with ERX_DEVICE_RESET_DONE
 * before any queue's address is written; its continuation writes every vector with the route's
 * entry and reads it back, and installs each queue; each post's doorbell is the 16-bit queue
 * index at the notify region's offset plus the queue's queue_notify_off times the region's
 * multiplier. A vector read back as NO_VECTOR refuses it with ERX_ENOTSUP and a doorbell past
 * the notify region with ERX_EINVAL, each leaving the device FAILED and no queue ready. A queue
 * number past queue_select's 16 bits is refused, and a queue made while the negotiation is
 * paused drops the pause, so the driver begins again and the new queue is installed with the rest.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "liberx/backend/api.h"
#include "otp/erts/emulator/nifs/erxos/erx_device.h"
#include "test/fixtures/erx_boot_info_stub.h"
#include "test/fixtures/erx_dma_arch_counting.h"

#define CHECK(condition)							\
	do {									\
		if (!(condition)) {						\
			printf("FAILED %s:%d: %s\n", __FILE__, __LINE__, #condition); \
			exit(1);						\
		}								\
	} while (0)

#define LOG_MAX		4096u
#define QUEUE_SIZE	16u
#define BUFFER_SIZE	512u

/* The function's layout: the MSI-X table in BAR 1, every virtio region in BAR 4. */
#define TABLE_BAR	1u
#define REGION_BAR	4u
#define MSI_ADDRESS	UINT64_C(0xfee01000)
#define MSI_DATA	UINT32_C(0x41)
#define NOTIFY_OFFSET	UINT32_C(0x3000)
#define NOTIFY_LENGTH	UINT32_C(0x1000)
#define NOTIFY_STRIDE	UINT32_C(4)

/* The common region's registers at their offsets in it (Virtio 1.2, 4.1.4.3), which is at 0 of BAR 4. */
#define CONFIG_MSIX_VECTOR	0x10u
#define DEVICE_STATUS		0x14u
#define QUEUE_SELECT		0x16u
#define QUEUE_MSIX_VECTOR	0x1au
#define QUEUE_ENABLE		0x1cu
#define QUEUE_NOTIFY_OFF	0x1eu
#define QUEUE_DESC_LOW		0x20u
#define QUEUE_DEVICE_HIGH	0x34u

#define STATUS_FAILED		0x80u
#define STATUS_RUNNING		0x0fu	/* ACKNOWLEDGE, DRIVER, DRIVER_OK and FEATURES_OK */

/* Every access the NIF made, in order: its window, offset and width, and for a store its value. */
typedef struct access {
	bool			store;
	volatile uint8_t	*window;
	uint64_t		offset;
	uint8_t			width;
	uint64_t		value;
} access_t;

static access_t log_entries[LOG_MAX];
static uint32_t accesses;
/* BAR 4's mapping, known from the first store to the device status. */
static volatile uint8_t *regions;
/* The device's answers the harness replaces, UINT64_MAX for none. */
static uint64_t vector_answer = UINT64_MAX, notify_off_answer = UINT64_MAX;

static void
logged(bool store, volatile uint8_t *window, uint64_t offset, uint8_t width, uint64_t value)
{
	CHECK(accesses < LOG_MAX);
	log_entries[accesses++] = (access_t){ .store = store, .window = window, .offset = offset, .width = width,
	    .value = value };
}

/* The stand-in's windows are plain memory, as the device model has them. */
uint8_t
erx_device_access_load8(volatile uint8_t *at, uint64_t offset)
{
	logged(false, at, offset, 8, 0);
	return (*(at + offset));
}

void
erx_device_access_store8(volatile uint8_t *at, uint64_t offset, uint8_t value)
{
	if (offset == DEVICE_STATUS && regions == NULL)
		regions = at;
	logged(true, at, offset, 8, value);
	*(at + offset) = value;
}

uint16_t
erx_device_access_load16(volatile uint8_t *at, uint64_t offset)
{
	logged(false, at, offset, 16, 0);
	if (at == regions && offset == QUEUE_MSIX_VECTOR && vector_answer != UINT64_MAX)
		return ((uint16_t)vector_answer);
	if (at == regions && offset == QUEUE_NOTIFY_OFF && notify_off_answer != UINT64_MAX)
		return ((uint16_t)notify_off_answer);
	return (*(volatile uint16_t *)(void *)(at + offset));
}

void
erx_device_access_store16(volatile uint8_t *at, uint64_t offset, uint16_t value)
{
	logged(true, at, offset, 16, value);
	*(volatile uint16_t *)(void *)(at + offset) = value;
}

uint32_t
erx_device_access_load32(volatile uint8_t *at, uint64_t offset)
{
	logged(false, at, offset, 32, 0);
	return (*(volatile uint32_t *)(void *)(at + offset));
}

void
erx_device_access_store32(volatile uint8_t *at, uint64_t offset, uint32_t value)
{
	logged(true, at, offset, 32, value);
	*(volatile uint32_t *)(void *)(at + offset) = value;
}

uint64_t
erx_device_access_load64(volatile uint8_t *at, uint64_t offset)
{
	(void)at;
	(void)offset;
	CHECK(false);	/* virtio-pci has no 64-bit register */
	return (0);
}

void
erx_device_access_store64(volatile uint8_t *at, uint64_t offset, uint64_t value)
{
	(void)at;
	(void)offset;
	(void)value;
	CHECK(false);
}

/* A stand-in maps nothing and takes no line, so the kernel calls below are never made. */
int
erx_mem_create_physical(uint64_t budget, uint64_t resource, uint64_t base, uint64_t size, uint32_t attr, uint64_t *mem)
{
	(void)budget, (void)resource, (void)base, (void)size, (void)attr, (void)mem;
	CHECK(false);
	return (ERX_ENOTSUP);
}

int
erx_mem_dma_addr(uint64_t mem, uint64_t offset, uint64_t *addr)
{
	(void)mem, (void)offset, (void)addr;
	CHECK(false);
	return (ERX_ENOTSUP);
}

int
erx_vm_reserve(uint64_t space, uint64_t addr, uint64_t size, uint32_t flags, uint64_t *reserved)
{
	(void)space, (void)addr, (void)size, (void)flags, (void)reserved;
	CHECK(false);
	return (ERX_ENOTSUP);
}

int
erx_vm_map(uint64_t space, uint64_t addr, uint64_t size, uint64_t mem, uint64_t offset, uint32_t prot)
{
	(void)space, (void)addr, (void)size, (void)mem, (void)offset, (void)prot;
	CHECK(false);
	return (ERX_ENOTSUP);
}

int
erx_vm_release(uint64_t space, uint64_t addr, uint64_t size)
{
	(void)space, (void)addr, (void)size;
	CHECK(false);
	return (ERX_ENOTSUP);
}

int
erx_irq_create(uint64_t budget, uint64_t resource, uint32_t kind, uint64_t selector, uint64_t *irq,
    erx_msi_message_t *message)
{
	(void)budget, (void)resource, (void)kind, (void)selector, (void)irq, (void)message;
	CHECK(false);
	return (ERX_ENOTSUP);
}

/* The index of the last store of `width` bits at `offset` of `window` from entry `from` on; CHECKs one exists. */
static uint32_t
last_store(volatile uint8_t *window, uint64_t offset, uint8_t width, uint32_t from)
{
	for (uint32_t at = accesses; at-- > from;) {
		const access_t *const entry = &log_entries[at];

		if (entry->store && entry->window == window && entry->offset == offset && entry->width == width)
			return (at);
	}
	CHECK(false);
	return (0);
}

/* Whether any store from entry `from` on lies in [first, end) of `window`. */
static bool
stored_within(volatile uint8_t *window, uint64_t first, uint64_t end, uint32_t from)
{
	for (uint32_t at = from; at < accesses; at++) {
		const access_t *const entry = &log_entries[at];

		if (entry->store && entry->window == window && entry->offset >= first && entry->offset < end)
			return (true);
	}
	return (false);
}

/* The function's spec: a virtio-pci block device with its regions in BAR 4 and a two-entry table in BAR 1. */
static erx_device_spec_t
function_spec(void)
{
	erx_device_spec_t spec = { .peripheral = "virtio_pci_blk", .peripheral_length = 14,
	    .form = ERX_DEVICE_FORM_STAND_IN, .fixed = TABLE_BAR,
	    .msix = { .address = MSI_ADDRESS, .data = MSI_DATA, .bar = TABLE_BAR, .offset = 0, .entries = 2 } };

	spec.windows[TABLE_BAR].present = true;
	spec.windows[REGION_BAR].present = true;
	spec.regions[ERX_PCIE_VIRTIO_CFG_COMMON] = (erx_pcie_region_t){ .bar = REGION_BAR, .offset = 0, .length = 0x1000 };
	spec.regions[ERX_PCIE_VIRTIO_CFG_ISR] = (erx_pcie_region_t){ .bar = REGION_BAR, .offset = 0x1000, .length = 0x1000 };
	spec.regions[ERX_PCIE_VIRTIO_CFG_DEVICE] = (erx_pcie_region_t){ .bar = REGION_BAR, .offset = 0x2000,
	    .length = 0x1000 };
	spec.regions[ERX_PCIE_VIRTIO_CFG_NOTIFY] = (erx_pcie_region_t){ .bar = REGION_BAR, .offset = NOTIFY_OFFSET,
	    .length = NOTIFY_LENGTH, .stride = NOTIFY_STRIDE };
	return (spec);
}

/* One request of one piece the device reads, posted on `queue`. */
static int
post_one(const erx_device_t *device, uint32_t queue, uint64_t tag)
{
	static const uint8_t bytes[16] = { 1, 2, 3, 4 };
	const erx_device_piece_t piece = { .data = bytes, .length = sizeof(bytes) };
	const erx_device_request_t request = { .tag = tag, .pieces = &piece, .count = 1 };
	uint32_t posted = 0;
	const int status = erx_device_post_many(device, queue, &request, 1, &posted);

	CHECK(status != ERX_OK || posted == 1);
	return (status);
}

/*
 * The negotiation's first call: the reset, the MSI-X table written from the route (entry 0 the
 * message, unmasked; entry 1 masked), then the pause, with nothing written past the status and
 * the table, and no queue's address.
 */
static void
check_pause(const erx_device_t *device, volatile uint8_t **table)
{
	const uint32_t from = accesses;
	uint64_t accepted = 0;
	uint32_t data;

	CHECK(erx_device_negotiate(device, 0, false, &accepted) == ERX_DEVICE_RESET_DONE);
	CHECK(regions != NULL && log_entries[last_store(regions, DEVICE_STATUS, 8, from)].value == 0);
	data = last_store(log_entries[accesses - 1].window, 8, 32, from);
	*table = log_entries[data].window;
	CHECK(*table != regions && log_entries[data].value == MSI_DATA);
	CHECK(log_entries[last_store(*table, 0, 32, from)].value == (MSI_ADDRESS & UINT32_MAX));
	CHECK(log_entries[last_store(*table, 12, 32, from)].value == 0);
	CHECK((log_entries[last_store(*table, ERX_PCIE_MSIX_ENTRY_SIZE + 12, 32, from)].value & 1) == 1);
	/* entry 0's data read back last */
	CHECK(!log_entries[accesses - 1].store && log_entries[accesses - 1].offset == 8);
	CHECK(!stored_within(regions, DEVICE_STATUS + 1, NOTIFY_OFFSET + NOTIFY_LENGTH, from));
	CHECK(!stored_within(regions, 0, DEVICE_STATUS, from));
}

/*
 * The continuation: the configuration's vector and each queue's written with the route's entry
 * 0 and read back, each queue enabled after its addresses, and the device running.
 */
static void
check_continue(const erx_device_t *device)
{
	const uint32_t from = accesses;
	uint64_t accepted = 0;
	uint32_t enable;

	CHECK(erx_device_negotiate(device, 0, true, &accepted) == ERX_OK);
	CHECK(accepted == UINT64_C(1) << ERX_VIRTIO_F_VERSION_1);
	CHECK(log_entries[last_store(regions, DEVICE_STATUS, 8, from)].value == STATUS_RUNNING);
	CHECK(log_entries[last_store(regions, CONFIG_MSIX_VECTOR, 16, from)].value == 0);
	enable = last_store(regions, QUEUE_ENABLE, 16, from);
	CHECK(log_entries[enable].value == 1 && log_entries[last_store(regions, QUEUE_MSIX_VECTOR, 16, from)].value == 0);
	CHECK(last_store(regions, QUEUE_DESC_LOW, 32, from) < enable && last_store(regions, QUEUE_DEVICE_HIGH, 32, from) < enable);
	/* No continuation without a pause. */
	CHECK(erx_device_negotiate(device, 0, true, &accepted) == ERX_EINVAL);
}

/* Each post's doorbell: the queue's index, 16 bits, at its element of the notify region. */
static void
check_doorbell(const erx_device_t *device, uint32_t queue, uint32_t index)
{
	const access_t *last;

	CHECK(post_one(device, queue, 7) == ERX_OK);
	last = &log_entries[accesses - 1];
	CHECK(last->store && last->window == regions && last->width == 16 && last->value == index);
	/* The stand-in's queue_notify_off is the queue's index. */
	CHECK(last->offset == NOTIFY_OFFSET + (uint64_t)index * NOTIFY_STRIDE);
}

/*
 * A refused continuation: its status, FAILED written, no queue's address or enable written to
 * the device, and no queue ready.
 */
static void
check_refused(const erx_device_t *device, uint32_t queue, int status)
{
	const uint32_t from = accesses;
	uint64_t accepted = 0;
	volatile uint8_t *table;

	check_pause(device, &table);
	CHECK(erx_device_negotiate(device, 0, true, &accepted) == status);
	CHECK((log_entries[last_store(regions, DEVICE_STATUS, 8, from)].value & STATUS_FAILED) != 0);
	CHECK(!stored_within(regions, QUEUE_ENABLE, QUEUE_ENABLE + 2, from));
	CHECK(!stored_within(regions, QUEUE_DESC_LOW, QUEUE_DEVICE_HIGH + 4, from));
	CHECK(post_one(device, queue, 9) != ERX_OK);
}

int
main(void)
{
	const erx_device_spec_t spec = function_spec();
	const erx_device_t *device;
	volatile uint8_t *table;
	uint32_t opened, queues[2], extra;
	uint64_t accepted = 0;

	CHECK(erx_device_open(&spec, NULL, NULL, &opened, NULL) == ERX_OK);
	device = erx_device_get(opened);
	CHECK(device != NULL);
	CHECK(erx_device_queue_create(device, 0, QUEUE_SIZE, BUFFER_SIZE, &queues[0]) == ERX_OK);
	CHECK(erx_device_queue_create(device, 1, QUEUE_SIZE, BUFFER_SIZE, &queues[1]) == ERX_OK);
	/* A queue number past queue_select's 16 bits is refused, not cut to another queue's. */
	CHECK(erx_device_queue_create(device, 0x10000, QUEUE_SIZE, BUFFER_SIZE, &extra) == ERX_EINVAL);
	/* Nothing to continue before a negotiation has paused. */
	CHECK(erx_device_negotiate(device, 0, true, &accepted) == ERX_EINVAL);

	check_pause(device, &table);
	/* A negotiation begun again while paused starts over. */
	check_pause(device, &table);
	CHECK(post_one(device, queues[0], 1) != ERX_OK);
	check_continue(device);
	check_doorbell(device, queues[0], 0);
	check_doorbell(device, queues[1], 1);

	/* A vector the device cannot take reads back NO_VECTOR (Virtio 1.2, 4.1.5.1.2.2). */
	vector_answer = ERX_VIRTIO_MSI_NO_VECTOR;
	check_refused(device, queues[0], ERX_ENOTSUP);
	vector_answer = UINT64_MAX;
	/* A queue_notify_off whose element ends past the notify region. */
	notify_off_answer = NOTIFY_LENGTH / NOTIFY_STRIDE;
	check_refused(device, queues[1], ERX_EINVAL);
	notify_off_answer = UINT64_MAX;

	/* A queue made while paused drops the pause, which would never install it. */
	check_pause(device, &table);
	CHECK(erx_device_queue_create(device, 2, QUEUE_SIZE, BUFFER_SIZE, &extra) == ERX_OK);
	CHECK(erx_device_negotiate(device, 0, true, &accepted) == ERX_EINVAL);

	/* The device runs again once negotiated afresh, the new queue with it. */
	check_pause(device, &table);
	check_continue(device);
	check_doorbell(device, queues[1], 1);
	check_doorbell(device, extra, 2);
	printf("erx_device virtio_pci done\n");
	return (0);
}
