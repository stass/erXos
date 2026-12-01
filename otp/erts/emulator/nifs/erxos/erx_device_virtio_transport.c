/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Virtio's negotiation over either transport (erx_device_virtio_transport.h). Each phase
 * below issues one access; erx_virtio_transport_step judges the answer to the phase that
 * issued it and issues the next. `at` counts within a phase that repeats: the feature word
 * (0 and 1) or the queue.
 */

#include "erx_device_virtio_transport.h"

#include "erx/abi.h"
#include "erx_device_virtio_core.h"

/*
 * Seeded faults of the host test (test/host/erx_device_virtio_transport_test.rb), each removing
 * a rule the core exists for; replaying the fuzz target's seeds with one defined fails too.
 */
#ifdef ERX_VIRTIO_SEED_VECTOR_UNCHECKED
#define SEED_VECTOR_UNCHECKED	true
#else
#define SEED_VECTOR_UNCHECKED	false
#endif
#ifdef ERX_VIRTIO_SEED_NO_PAUSE
#define SEED_NO_PAUSE		true
#else
#define SEED_NO_PAUSE		false
#endif
#ifdef ERX_VIRTIO_SEED_INSTALL_EARLY
#define SEED_INSTALL_EARLY	true
#else
#define SEED_INSTALL_EARLY	false
#endif
#ifdef ERX_VIRTIO_SEED_PRODUCT_32
#define SEED_PRODUCT_32		true
#else
#define SEED_PRODUCT_32		false
#endif

enum phase {
	PHASE_VERSION,			/* mmio */
	PHASE_RESET,
	PHASE_RESET_READ,
	PHASE_RESET_QUEUES,
	PHASE_TABLE,			/* pci */
	PHASE_PAUSE,			/* pci */
	PHASE_ACKNOWLEDGE,
	PHASE_DRIVER,
	PHASE_OFFER_SELECT,
	PHASE_OFFER,
	PHASE_ACCEPT_SELECT,
	PHASE_ACCEPT,
	PHASE_FEATURES_OK,
	PHASE_FEATURES_OK_READ,
	PHASE_CONFIG_VECTOR,		/* pci */
	PHASE_CONFIG_VECTOR_READ,	/* pci */
	PHASE_QUEUE_SELECT,
	PHASE_QUEUE_READY,
	PHASE_QUEUE_SIZE,
	PHASE_QUEUE_VECTOR,		/* pci */
	PHASE_QUEUE_VECTOR_READ,	/* pci */
	PHASE_QUEUE_NOTIFY_OFF,		/* pci */
	PHASE_INSTALL,
	PHASE_DRIVER_OK,
	PHASE_FAILED,
	PHASE_DONE,
};

static bool
is_pci(const erx_virtio_transport_t *transport)
{
	return (transport->args.kind == ERX_VIRTIO_TRANSPORT_PCI);
}

static void
end(erx_virtio_transport_t *transport, int status)
{
	transport->step = PHASE_DONE;
	transport->op = ERX_VIRTIO_OP_DONE;
	transport->status = status;
}

static void
effect(erx_virtio_transport_t *transport, uint32_t phase, erx_virtio_transport_op_t op)
{
	transport->step = phase;
	transport->op = op;
}

static void
read_register(erx_virtio_transport_t *transport, uint32_t phase, erx_virtio_register_t reg)
{
	transport->step = phase;
	transport->op = ERX_VIRTIO_OP_READ;
	transport->reg = reg;
}

static void
write_register(erx_virtio_transport_t *transport, uint32_t phase, erx_virtio_register_t reg, uint64_t value)
{
	transport->step = phase;
	transport->op = ERX_VIRTIO_OP_WRITE;
	transport->reg = reg;
	transport->value = value;
}

/* A refusal after the reset: FAILED written over the status reached, then the end with `status`. */
static void
fail(erx_virtio_transport_t *transport, int status)
{
	transport->status = status;
	write_register(transport, PHASE_FAILED, ERX_VIRTIO_REG_STATUS,
	    transport->device_status | transport->args.bits.failed);
}

/* Whether a vector read back is the one written. */
static bool
vector_kept(const erx_virtio_transport_t *transport, uint64_t answer)
{
	return (SEED_VECTOR_UNCHECKED || answer == transport->args.vector);
}

/*
 * The doorbell of a queue whose queue_notify_off read `answer`: the element at that 16-bit
 * value times the 32-bit stride, a product that fits 48 bits, 2-byte aligned and with its 2
 * bytes inside the notify region (4.1.4.4), stored in `element` only then. False for a value
 * wider than the register or any other element.
 */
static bool
doorbell(const erx_virtio_transport_t *transport, uint64_t answer, uint64_t *element)
{
	const uint64_t length = transport->args.notify_length;
	const uint64_t product = answer * transport->args.notify_stride;
	const uint64_t at = SEED_PRODUCT_32 ? (uint32_t)product : product;

	if (answer > UINT16_MAX || at % 2 != 0 || at > length || length - at < 2)
		return (false);
	*element = at;
	return (true);
}

/* The first phase of the queues' checks, or the installs once every queue is checked. */
static void
queue_select(erx_virtio_transport_t *transport)
{
	if (transport->at == transport->count || (SEED_INSTALL_EARLY && transport->at == 1)) {
		transport->at = 0;
		transport->queue = 0;
		if (transport->count == 0)
			write_register(transport, PHASE_DRIVER_OK, ERX_VIRTIO_REG_STATUS,
			    transport->device_status | transport->args.bits.driver_ok);
		else
			effect(transport, PHASE_INSTALL, ERX_VIRTIO_OP_INSTALL);
		return;
	}
	write_register(transport, PHASE_QUEUE_SELECT, ERX_VIRTIO_REG_QUEUE_SEL, transport->queues[transport->at].index);
}

/* The next queue's checks, after the last check of queue `at`. */
static void
queue_checked(erx_virtio_transport_t *transport)
{
	transport->at++;
	queue_select(transport);
}

/* After FEATURES_OK reads back: the configuration's vector on virtio-pci, then the queues. */
static void
features_kept(erx_virtio_transport_t *transport)
{
	transport->at = 0;
	if (is_pci(transport))
		write_register(transport, PHASE_CONFIG_VECTOR, ERX_VIRTIO_REG_CONFIG_VECTOR, transport->args.vector);
	else
		queue_select(transport);
}

/* ACKNOWLEDGE, the first status bit, written once the reset's steps are done. */
static void
acknowledge(erx_virtio_transport_t *transport)
{
	transport->device_status = transport->args.bits.acknowledge;
	write_register(transport, PHASE_ACKNOWLEDGE, ERX_VIRTIO_REG_STATUS, transport->device_status);
}

void
erx_virtio_transport_begin(erx_virtio_transport_t *transport, const erx_virtio_transport_args_t *args,
    erx_virtio_transport_queue_t *queues, uint32_t count)
{
	*transport = (erx_virtio_transport_t){ .args = *args, .queues = queues, .count = count };
	for (uint32_t at = 0; at < count; at++)
		queues[at].doorbell = 0;
	if (is_pci(transport))
		write_register(transport, PHASE_RESET, ERX_VIRTIO_REG_STATUS, 0);
	else
		read_register(transport, PHASE_VERSION, ERX_VIRTIO_REG_VERSION);
}

void
erx_virtio_transport_step(erx_virtio_transport_t *transport, uint64_t answer)
{
	switch ((enum phase)transport->step) {
	case PHASE_VERSION:
		if (answer != ERX_VIRTIO_MMIO_VERSION)
			end(transport, ERX_ENOTSUP);
		else
			write_register(transport, PHASE_RESET, ERX_VIRTIO_REG_STATUS, 0);
		return;
	case PHASE_RESET:
		read_register(transport, PHASE_RESET_READ, ERX_VIRTIO_REG_STATUS);
		return;
	case PHASE_RESET_READ:
		if (answer != 0)
			end(transport, ERX_EBUSY);	/* nothing was set to write FAILED over */
		else
			effect(transport, PHASE_RESET_QUEUES, ERX_VIRTIO_OP_RESET_QUEUES);
		return;
	case PHASE_RESET_QUEUES:
		if (is_pci(transport))
			effect(transport, PHASE_TABLE, ERX_VIRTIO_OP_TABLE);
		else
			acknowledge(transport);
		return;
	case PHASE_TABLE:
		if ((int)answer != ERX_OK)
			fail(transport, (int)answer);
		else if (SEED_NO_PAUSE)
			acknowledge(transport);
		else
			effect(transport, PHASE_PAUSE, ERX_VIRTIO_OP_PAUSE);
		return;
	case PHASE_PAUSE:
		acknowledge(transport);
		return;
	case PHASE_ACKNOWLEDGE:
		transport->device_status |= transport->args.bits.driver;
		write_register(transport, PHASE_DRIVER, ERX_VIRTIO_REG_STATUS, transport->device_status);
		return;
	case PHASE_DRIVER:
		transport->at = 0;
		write_register(transport, PHASE_OFFER_SELECT, ERX_VIRTIO_REG_DEVICE_FEATURE_SEL, 0);
		return;
	case PHASE_OFFER_SELECT:
		read_register(transport, PHASE_OFFER, ERX_VIRTIO_REG_DEVICE_FEATURE);
		return;
	case PHASE_OFFER:
		transport->offered |= (answer & UINT32_MAX) << (32 * transport->at);
		if (++transport->at < 2) {
			write_register(transport, PHASE_OFFER_SELECT, ERX_VIRTIO_REG_DEVICE_FEATURE_SEL, transport->at);
		} else if (!erx_split_ring_features(transport->args.wanted, transport->offered, &transport->accepted)) {
			fail(transport, ERX_ENOTSUP);
		} else {
			transport->at = 0;
			write_register(transport, PHASE_ACCEPT_SELECT, ERX_VIRTIO_REG_DRIVER_FEATURE_SEL, 0);
		}
		return;
	case PHASE_ACCEPT_SELECT:
		write_register(transport, PHASE_ACCEPT, ERX_VIRTIO_REG_DRIVER_FEATURE,
		    (transport->accepted >> (32 * transport->at)) & UINT32_MAX);
		return;
	case PHASE_ACCEPT:
		if (++transport->at < 2) {
			write_register(transport, PHASE_ACCEPT_SELECT, ERX_VIRTIO_REG_DRIVER_FEATURE_SEL,
			    transport->at);
		} else {
			transport->device_status |= transport->args.bits.features_ok;
			write_register(transport, PHASE_FEATURES_OK, ERX_VIRTIO_REG_STATUS, transport->device_status);
		}
		return;
	case PHASE_FEATURES_OK:
		read_register(transport, PHASE_FEATURES_OK_READ, ERX_VIRTIO_REG_STATUS);
		return;
	case PHASE_FEATURES_OK_READ:
		if ((answer & transport->args.bits.features_ok) == 0)
			fail(transport, ERX_ENOTSUP);
		else
			features_kept(transport);
		return;
	case PHASE_CONFIG_VECTOR:
		read_register(transport, PHASE_CONFIG_VECTOR_READ, ERX_VIRTIO_REG_CONFIG_VECTOR);
		return;
	case PHASE_CONFIG_VECTOR_READ:
		if (!vector_kept(transport, answer))
			fail(transport, ERX_ENOTSUP);
		else
			queue_select(transport);
		return;
	case PHASE_QUEUE_SELECT:
		read_register(transport, PHASE_QUEUE_READY, ERX_VIRTIO_REG_QUEUE_READY);
		return;
	case PHASE_QUEUE_READY:
		if (answer != 0)
			fail(transport, ERX_EBUSY);
		else
			read_register(transport, PHASE_QUEUE_SIZE, ERX_VIRTIO_REG_QUEUE_SIZE);
		return;
	case PHASE_QUEUE_SIZE:
		if (answer < transport->queues[transport->at].size)
			fail(transport, ERX_ERANGE);
		else if (is_pci(transport))
			write_register(transport, PHASE_QUEUE_VECTOR, ERX_VIRTIO_REG_QUEUE_VECTOR,
			    transport->args.vector);
		else
			queue_checked(transport);
		return;
	case PHASE_QUEUE_VECTOR:
		read_register(transport, PHASE_QUEUE_VECTOR_READ, ERX_VIRTIO_REG_QUEUE_VECTOR);
		return;
	case PHASE_QUEUE_VECTOR_READ:
		if (!vector_kept(transport, answer))
			fail(transport, ERX_ENOTSUP);
		else
			read_register(transport, PHASE_QUEUE_NOTIFY_OFF, ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF);
		return;
	case PHASE_QUEUE_NOTIFY_OFF:
		if (!doorbell(transport, answer, &transport->queues[transport->at].doorbell))
			fail(transport, ERX_EINVAL);
		else
			queue_checked(transport);
		return;
	case PHASE_INSTALL:
		if ((int)answer != ERX_OK) {
			fail(transport, (int)answer);
		} else if (++transport->queue < transport->count) {
			effect(transport, PHASE_INSTALL, ERX_VIRTIO_OP_INSTALL);
		} else {
			write_register(transport, PHASE_DRIVER_OK, ERX_VIRTIO_REG_STATUS,
			    transport->device_status | transport->args.bits.driver_ok);
		}
		return;
	case PHASE_DRIVER_OK:
		end(transport, ERX_OK);
		return;
	case PHASE_FAILED:
		end(transport, transport->status);
		return;
	case PHASE_DONE:
		return;
	}
}

bool
erx_virtio_transport_reaches(erx_virtio_transport_kind_t kind, erx_virtio_register_t reg)
{
	switch (reg) {
	case ERX_VIRTIO_REG_VERSION:
		return (kind == ERX_VIRTIO_TRANSPORT_MMIO);
	case ERX_VIRTIO_REG_CONFIG_VECTOR:
	case ERX_VIRTIO_REG_QUEUE_VECTOR:
	case ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF:
		return (kind == ERX_VIRTIO_TRANSPORT_PCI);
	case ERX_VIRTIO_REG_STATUS:
	case ERX_VIRTIO_REG_DEVICE_FEATURE_SEL:
	case ERX_VIRTIO_REG_DEVICE_FEATURE:
	case ERX_VIRTIO_REG_DRIVER_FEATURE_SEL:
	case ERX_VIRTIO_REG_DRIVER_FEATURE:
	case ERX_VIRTIO_REG_QUEUE_SEL:
	case ERX_VIRTIO_REG_QUEUE_READY:
	case ERX_VIRTIO_REG_QUEUE_SIZE:
		return (true);
	}
	return (false);
}
