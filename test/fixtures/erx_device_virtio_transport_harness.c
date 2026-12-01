/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The negotiation's core over both transports (erx_device_virtio_transport.h) against a model
 * device whose answers each case sets: the access sequence of an honest device of each
 * transport, and each refusal with FAILED written over the status reached. Every run is checked
 * for what the core must never do whatever the device answers: reach a register its transport's
 * table lacks, install a queue on virtio-pci before the pause, reach DRIVER_OK with a vector
 * that did not read back, or keep a doorbell whose 2 bytes pass the notify region, judged with
 * the harness's own 64-bit product. Prints "FAILED <case>: <rule>" for the first broken rule.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "erx/abi.h"
#include "erx_device_virtio_transport.h"

#define QUEUES		2u
#define VECTOR		0u
#define BIT(n)		(UINT64_C(1) << (n))

static const erx_virtio_status_bits_t bits = {
	.acknowledge = 1, .driver = 2, .driver_ok = 4, .features_ok = 8, .failed = 128,
};

/* The device: what it offers and how it answers; the registers it keeps. */
typedef struct model {
	erx_virtio_transport_kind_t	kind;
	uint64_t	version;
	uint64_t	offered;
	bool		reset_sticks;		/* the status never reads 0 */
	bool		refuse_features;	/* FEATURES_OK not kept */
	bool		maps_vectors;		/* else every vector reads back VIRTIO_MSI_NO_VECTOR */
	bool		ready_sticks;		/* a queue reads ready after the reset */
	uint64_t	size_max[QUEUES];
	uint64_t	notify_off[QUEUES];
	uint64_t	notify_length;
	uint32_t	stride;
	int		table;			/* TABLE's answer */
	int		install;		/* INSTALL's answer */
	/* Kept: */
	uint64_t	status, feature_sel, driver_sel, accepted, queue_sel, config_vector;
	uint64_t	queue_vector[QUEUES];
	bool		paused;
	uint32_t	checked;		/* queues whose last check was read */
	uint32_t	accesses;
} model_t;

typedef struct outcome {
	int		status;
	uint64_t	accepted;
	uint64_t	last_status;		/* the last status written */
	erx_virtio_transport_queue_t queues[QUEUES];
} outcome_t;

static const char *current = "start";

static void
failed(const char *rule)
{
	printf("FAILED %s: %s\n", current, rule);
	exit(1);
}

static void
expect(bool holds, const char *rule)
{
	if (!holds)
		failed(rule);
}

static model_t
honest(erx_virtio_transport_kind_t kind)
{
	return ((model_t){
		.kind = kind, .version = ERX_VIRTIO_MMIO_VERSION,
		.offered = BIT(ERX_VIRTIO_F_VERSION_1) | BIT(5) | BIT(ERX_VIRTIO_F_RING_PACKED),
		.maps_vectors = true, .size_max = { 256, 256 }, .notify_off = { 0, 1 },
		.notify_length = 0x1000, .stride = 4, .table = ERX_OK, .install = ERX_OK,
	});
}

static uint64_t
read_register(model_t *model, erx_virtio_register_t reg)
{
	const uint64_t queue = model->queue_sel < QUEUES ? model->queue_sel : 0;

	switch (reg) {
	case ERX_VIRTIO_REG_VERSION:
		return (model->version);
	case ERX_VIRTIO_REG_STATUS:
		if (model->reset_sticks)
			return (bits.failed);
		return (model->refuse_features ? model->status & ~bits.features_ok : model->status);
	case ERX_VIRTIO_REG_DEVICE_FEATURE:
		return (model->feature_sel < 2 ? (model->offered >> (32 * model->feature_sel)) & UINT32_MAX : 0);
	case ERX_VIRTIO_REG_QUEUE_READY:
		return (model->ready_sticks ? 1 : 0);
	case ERX_VIRTIO_REG_QUEUE_SIZE:
		return (model->size_max[queue]);
	case ERX_VIRTIO_REG_CONFIG_VECTOR:
		return (model->config_vector);
	case ERX_VIRTIO_REG_QUEUE_VECTOR:
		return (model->queue_vector[queue]);
	case ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF:
		return (model->notify_off[queue]);
	case ERX_VIRTIO_REG_DEVICE_FEATURE_SEL:
	case ERX_VIRTIO_REG_DRIVER_FEATURE_SEL:
	case ERX_VIRTIO_REG_DRIVER_FEATURE:
	case ERX_VIRTIO_REG_QUEUE_SEL:
		break;
	}
	failed("the core reads only the registers it judges");
	return (0);
}

static void
write_register(model_t *model, erx_virtio_register_t reg, uint64_t value, outcome_t *outcome)
{
	const uint64_t vector = model->maps_vectors ? value : ERX_VIRTIO_MSI_NO_VECTOR;

	switch (reg) {
	case ERX_VIRTIO_REG_STATUS:
		model->status = value;
		outcome->last_status = value;
		return;
	case ERX_VIRTIO_REG_DEVICE_FEATURE_SEL:
		model->feature_sel = value;
		return;
	case ERX_VIRTIO_REG_DRIVER_FEATURE_SEL:
		model->driver_sel = value;
		return;
	case ERX_VIRTIO_REG_DRIVER_FEATURE:
		expect(model->driver_sel < 2, "a feature word is written through its selector");
		model->accepted |= (value & UINT32_MAX) << (32 * model->driver_sel);
		return;
	case ERX_VIRTIO_REG_QUEUE_SEL:
		model->queue_sel = value;
		return;
	case ERX_VIRTIO_REG_CONFIG_VECTOR:
		model->config_vector = vector;
		return;
	case ERX_VIRTIO_REG_QUEUE_VECTOR:
		expect(model->queue_sel < QUEUES, "a vector is written for a selected queue");
		model->queue_vector[model->queue_sel] = vector;
		return;
	case ERX_VIRTIO_REG_VERSION:
	case ERX_VIRTIO_REG_DEVICE_FEATURE:
	case ERX_VIRTIO_REG_QUEUE_READY:
	case ERX_VIRTIO_REG_QUEUE_SIZE:
	case ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF:
		break;
	}
	failed("the core writes only the registers it owns");
}

/* One negotiation over the model, judged against what the core must never do. */
static outcome_t
negotiate(model_t *model)
{
	const erx_virtio_transport_args_t args = {
		.kind = model->kind, .bits = bits, .wanted = BIT(5) | BIT(6), .vector = VECTOR,
		.notify_length = model->notify_length, .notify_stride = model->stride,
	};
	outcome_t outcome = { .queues = { { .index = 0, .size = 128 }, { .index = 1, .size = 128 } } };
	erx_virtio_transport_t transport;
	uint64_t answer;

	erx_virtio_transport_begin(&transport, &args, outcome.queues, QUEUES);
	while (transport.op != ERX_VIRTIO_OP_DONE) {
		expect(++model->accesses < 1000, "a negotiation ends");
		answer = 0;
		switch (transport.op) {
		case ERX_VIRTIO_OP_READ:
			expect(erx_virtio_transport_reaches(model->kind, transport.reg),
			    "every register reached is in its transport's table");
			answer = read_register(model, transport.reg);
			if (transport.reg == (model->kind == ERX_VIRTIO_TRANSPORT_PCI ? ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF :
			    ERX_VIRTIO_REG_QUEUE_SIZE))
				model->checked++;
			break;
		case ERX_VIRTIO_OP_WRITE:
			expect(erx_virtio_transport_reaches(model->kind, transport.reg),
			    "every register reached is in its transport's table");
			write_register(model, transport.reg, transport.value, &outcome);
			break;
		case ERX_VIRTIO_OP_RESET_QUEUES:
			break;
		case ERX_VIRTIO_OP_TABLE:
			expect(model->kind == ERX_VIRTIO_TRANSPORT_PCI, "only virtio-pci has a table to write");
			answer = (uint64_t)model->table;
			break;
		case ERX_VIRTIO_OP_PAUSE:
			expect(model->kind == ERX_VIRTIO_TRANSPORT_PCI, "only virtio-pci pauses");
			model->paused = true;
			break;
		case ERX_VIRTIO_OP_INSTALL:
			expect(transport.queue < QUEUES, "an install names a queue of the negotiation");
			expect(model->checked == QUEUES, "every queue is checked before any is installed");
			if (model->kind == ERX_VIRTIO_TRANSPORT_PCI && !model->paused)
				failed("no queue address is written before the pause");
			answer = (uint64_t)model->install;
			break;
		case ERX_VIRTIO_OP_DONE:
			break;
		}
		erx_virtio_transport_step(&transport, answer);
	}
	outcome.status = transport.status;
	outcome.accepted = transport.accepted;
	if ((outcome.last_status & bits.driver_ok) != 0) {
		expect(outcome.status == ERX_OK, "DRIVER_OK is written only by a negotiation that succeeds");
		expect(model->maps_vectors, "a vector that did not read back refuses the negotiation");
	}
	for (uint32_t queue = 0; outcome.status == ERX_OK && model->kind == ERX_VIRTIO_TRANSPORT_PCI && queue < QUEUES;
	    queue++) {
		const uint64_t element = (model->notify_off[queue] & UINT16_MAX) * (uint64_t)model->stride;

		expect(outcome.queues[queue].doorbell == element, "a doorbell is queue_notify_off times the stride");
		expect(element + 2 <= model->notify_length, "a doorbell's 2 bytes lie inside the notify region");
	}
	return (outcome);
}

static void
refused(model_t model, int status, bool marked, const char *rule)
{
	const outcome_t outcome = negotiate(&model);

	expect(outcome.status == status, rule);
	expect(((outcome.last_status & bits.failed) != 0) == marked, "a refusal after the reset writes FAILED");
}

static void
check_honest(erx_virtio_transport_kind_t kind, const char *name)
{
	model_t model = honest(kind);
	outcome_t outcome;

	current = name;
	outcome = negotiate(&model);
	expect(outcome.status == ERX_OK, "an honest device negotiates");
	expect(outcome.accepted == (BIT(ERX_VIRTIO_F_VERSION_1) | BIT(5)), "the features accepted are the ring's");
	expect(model.accepted == outcome.accepted, "the device is given the features accepted");
	expect(outcome.last_status == (bits.acknowledge | bits.driver | bits.features_ok | bits.driver_ok),
	    "the status ends DRIVER_OK over every bit set before");
	expect(model.paused == (kind == ERX_VIRTIO_TRANSPORT_PCI), "virtio-pci pauses once, virtio-mmio never");
}

static void
check_refusals(erx_virtio_transport_kind_t kind, const char *name)
{
	model_t model;

	current = name;
	model = honest(kind);
	model.reset_sticks = true;
	refused(model, ERX_EBUSY, false, "a status that does not read 0 after the reset is ERX_EBUSY");
	model = honest(kind);
	model.offered = BIT(5);
	refused(model, ERX_ENOTSUP, true, "a device without VERSION_1 is ERX_ENOTSUP");
	model = honest(kind);
	model.refuse_features = true;
	refused(model, ERX_ENOTSUP, true, "FEATURES_OK not kept is ERX_ENOTSUP");
	model = honest(kind);
	model.ready_sticks = true;
	refused(model, ERX_EBUSY, true, "a queue still ready is ERX_EBUSY");
	model = honest(kind);
	model.size_max[1] = 64;
	refused(model, ERX_ERANGE, true, "a queue smaller than the driver's is ERX_ERANGE");
	model = honest(kind);
	model.size_max[0] = 0;
	refused(model, ERX_ERANGE, true, "a queue of size 0 is ERX_ERANGE");
	model = honest(kind);
	model.install = ERX_EINVAL;
	refused(model, ERX_EINVAL, true, "a refused install ends the negotiation with its status");
}

static void
check_pci_refusals(void)
{
	model_t model;

	current = "pci";
	model = honest(ERX_VIRTIO_TRANSPORT_PCI);
	model.maps_vectors = false;
	refused(model, ERX_ENOTSUP, true, "a vector that did not read back refuses the negotiation");
	model = honest(ERX_VIRTIO_TRANSPORT_PCI);
	model.table = ERX_ETIMEDOUT;
	refused(model, ERX_ETIMEDOUT, true, "a table not written ends the negotiation with its status");
	model = honest(ERX_VIRTIO_TRANSPORT_PCI);
	model.notify_off[1] = 0x400;
	refused(model, ERX_EINVAL, true, "a notify element past its region refuses the negotiation");
	model = honest(ERX_VIRTIO_TRANSPORT_PCI);
	model.notify_off[1] = 0x400;
	model.notify_length = 0x1001;
	refused(model, ERX_EINVAL, true, "a notify element whose 2 bytes end past the region refuses");
	model = honest(ERX_VIRTIO_TRANSPORT_PCI);
	model.notify_off[0] = 0x8000;
	model.notify_off[1] = 0x8000;
	model.stride = 0x20000;
	refused(model, ERX_EINVAL, true, "a notify element past its region refuses the negotiation");
	model = honest(ERX_VIRTIO_TRANSPORT_PCI);
	model.notify_off[1] = 1;
	model.stride = 3;
	refused(model, ERX_EINVAL, true, "an odd notify element refuses the negotiation");
	model = honest(ERX_VIRTIO_TRANSPORT_PCI);
	model.notify_off[1] = 0x7ff;
	model.stride = 2;
	expect(negotiate(&model).status == ERX_OK, "a doorbell ending at the region's end is taken");
}

static void
check_mmio_version(void)
{
	model_t model = honest(ERX_VIRTIO_TRANSPORT_MMIO);

	current = "mmio";
	model.version = 1;
	refused(model, ERX_ENOTSUP, false, "a legacy virtio-mmio transport is ERX_ENOTSUP before the reset");
}

int
main(void)
{
	check_honest(ERX_VIRTIO_TRANSPORT_MMIO, "mmio");
	check_honest(ERX_VIRTIO_TRANSPORT_PCI, "pci");
	check_refusals(ERX_VIRTIO_TRANSPORT_MMIO, "mmio");
	check_refusals(ERX_VIRTIO_TRANSPORT_PCI, "pci");
	check_pci_refusals();
	check_mmio_version();
	printf("erx_device_virtio_transport done\n");
	return (0);
}
