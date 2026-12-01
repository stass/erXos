/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Virtio's negotiation over either transport
 * (otp/erts/emulator/nifs/erxos/erx_device_virtio_transport.h) against a device whose every
 * answer is the input's. The input is a header: a byte whose bit 0 picks virtio-pci; a byte,
 * the queues (mod ERX_DEVICE_QUEUES_MAX + 1); a u32, the notify region's length; a u32, its
 * stride; a u16 per queue, the driver's size. Then each read takes the next value at the
 * register's width, a u32 for the version, the status and a feature word and a u16 for every
 * queue register and vector, and each TABLE or INSTALL a byte, 0 for success; an input that
 * ends answers 0. The target aborts when the core:
 *   reaches a register its transport's table does not give;
 *   installs a queue on virtio-pci before the pause, or pauses on virtio-mmio;
 *   installs a queue before every queue's checks are read, or after a refusal;
 *   writes DRIVER_OK, or ends with ERX_OK, after a vector read back other than written;
 *   ends with ERX_OK keeping a doorbell other than queue_notify_off times the stride, judged
 *     here with a 64-bit product, or whose 2 bytes pass the notify region, or that is odd;
 *   ends a refusal after the reset without FAILED written, or with FAILED and ERX_OK;
 *   takes more than a bounded number of steps.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

#include "erx/abi.h"
#include "erx_device.h"
#include "erx_device_virtio_transport.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define STEPS_MAX	256u

static const erx_virtio_status_bits_t bits = {
	.acknowledge = 1, .driver = 2, .driver_ok = 4, .features_ok = 8, .failed = 128,
};

typedef struct input {
	const uint8_t	*bytes;
	size_t		left;
} input_t;

static uint64_t
take(input_t *input, size_t width)
{
	uint64_t value = 0;

	for (size_t at = 0; at < width && input->left > 0; at++, input->left--)
		value |= (uint64_t)*input->bytes++ << (8 * at);
	return (value);
}

static void
check(bool holds)
{
	if (!holds)
		abort();
}

/* The width of a read of `reg`, in bytes. */
static size_t
width(erx_virtio_register_t reg)
{
	switch (reg) {
	case ERX_VIRTIO_REG_VERSION:
	case ERX_VIRTIO_REG_STATUS:
	case ERX_VIRTIO_REG_DEVICE_FEATURE:
	case ERX_VIRTIO_REG_DEVICE_FEATURE_SEL:
	case ERX_VIRTIO_REG_DRIVER_FEATURE_SEL:
	case ERX_VIRTIO_REG_DRIVER_FEATURE:
		return (4);
	case ERX_VIRTIO_REG_QUEUE_SEL:
	case ERX_VIRTIO_REG_QUEUE_READY:
	case ERX_VIRTIO_REG_QUEUE_SIZE:
	case ERX_VIRTIO_REG_CONFIG_VECTOR:
	case ERX_VIRTIO_REG_QUEUE_VECTOR:
	case ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF:
		return (2);
	}
	return (0);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	input_t input = { data, size };
	const bool pci = (take(&input, 1) & 1) != 0;
	const uint32_t count = (uint32_t)(take(&input, 1) % (ERX_DEVICE_QUEUES_MAX + 1));
	const erx_virtio_transport_args_t args = {
		.kind = pci ? ERX_VIRTIO_TRANSPORT_PCI : ERX_VIRTIO_TRANSPORT_MMIO, .bits = bits,
		.wanted = UINT64_MAX, .vector = 0,
		.notify_length = take(&input, 4), .notify_stride = (uint32_t)take(&input, 4),
	};
	erx_virtio_transport_queue_t queues[ERX_DEVICE_QUEUES_MAX];
	uint64_t notify_off[ERX_DEVICE_QUEUES_MAX] = { 0 };
	erx_virtio_transport_t transport;
	uint64_t selected = 0, last_status = 0, answer;
	bool paused = false, unmapped = false, reset = false;
	uint32_t steps = 0, checked = 0;
	int refused = ERX_OK;

	for (uint32_t at = 0; at < count; at++)
		queues[at] = (erx_virtio_transport_queue_t){ .index = at, .size = (uint32_t)take(&input, 2) };
	erx_virtio_transport_begin(&transport, &args, queues, count);
	while (transport.op != ERX_VIRTIO_OP_DONE) {
		check(++steps < STEPS_MAX);
		answer = 0;
		switch (transport.op) {
		case ERX_VIRTIO_OP_READ:
			check(erx_virtio_transport_reaches(args.kind, transport.reg));
			answer = take(&input, width(transport.reg));
			if (transport.reg == (pci ? ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF : ERX_VIRTIO_REG_QUEUE_SIZE))
				checked++;
			if (transport.reg == ERX_VIRTIO_REG_CONFIG_VECTOR ||
			    transport.reg == ERX_VIRTIO_REG_QUEUE_VECTOR)
				unmapped = unmapped || answer != args.vector;
			if (transport.reg == ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF && selected < ERX_DEVICE_QUEUES_MAX)
				notify_off[selected] = answer;
			break;
		case ERX_VIRTIO_OP_WRITE:
			check(erx_virtio_transport_reaches(args.kind, transport.reg));
			if (transport.reg == ERX_VIRTIO_REG_QUEUE_SEL)
				selected = transport.value;
			if (transport.reg == ERX_VIRTIO_REG_STATUS) {
				last_status = transport.value;
				check((last_status & bits.driver_ok) == 0 || !unmapped);
			}
			break;
		case ERX_VIRTIO_OP_RESET_QUEUES:
			reset = true;
			break;
		case ERX_VIRTIO_OP_TABLE:
			check(pci && reset);
			answer = take(&input, 1) == 0 ? ERX_OK : (uint64_t)(int64_t)ERX_ETIMEDOUT;
			break;
		case ERX_VIRTIO_OP_PAUSE:
			check(pci);
			paused = true;
			break;
		case ERX_VIRTIO_OP_INSTALL:
			check(transport.queue < count && (paused || !pci) && checked == count && refused == ERX_OK);
			refused = take(&input, 1) == 0 ? ERX_OK : ERX_EINVAL;
			answer = (uint64_t)(int64_t)refused;
			break;
		case ERX_VIRTIO_OP_DONE:
			break;
		}
		erx_virtio_transport_step(&transport, answer);
	}
	if (transport.status == ERX_OK) {
		check(!unmapped && (last_status & bits.driver_ok) != 0 && (last_status & bits.failed) == 0);
		for (uint32_t at = 0; pci && at < count; at++) {
			const uint64_t element = (notify_off[at] & UINT16_MAX) * (uint64_t)args.notify_stride;

			check(queues[at].doorbell == element && element % 2 == 0 && element + 2 <= args.notify_length);
		}
	} else if (reset) {
		check((last_status & bits.failed) != 0);
	}
	return (0);
}
