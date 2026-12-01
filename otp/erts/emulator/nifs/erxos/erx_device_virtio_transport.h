/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Virtio's negotiation over either transport, as one pure state machine
 * (docs/design-virtio-pci.md, "The transport seam in the NIF"). It reads no hardware, needs
 * nothing of ERTS and builds for the host, where its tests and its fuzz target run.
 *
 * Each step names the next access, a register by what it means to the negotiation, or an
 * effect only the caller can make, and takes the answer to it; the caller maps a register to
 * its transport's table and runs the access. The sequence is virtio's initialisation, section
 * 3.1.1, the same names on both transports:
 *
 *   on virtio-mmio, the version read first;
 *   the reset: status 0 written, read back 0 (else ERX_EBUSY), then RESET_QUEUES;
 *   on virtio-pci, TABLE, the MSI-X table written from the route, then PAUSE, where the caller
 *     answers `reset` to its driver and steps again once bus mastering is raised (V6: no
 *     queue address is written before);
 *   ACKNOWLEDGE, DRIVER, both feature words offered through their selector, those accepted
 *     (erx_split_ring_features) written through theirs, FEATURES_OK read back;
 *   on virtio-pci, config_msix_vector written with the route's entry and read back;
 *   per queue, checked before any queue is installed: its selector, ready read 0 (else
 *     ERX_EBUSY), its largest size at least the queue's (else ERX_ERANGE); on virtio-pci also
 *     its queue_msix_vector written and read back, and queue_notify_off read once, its doorbell
 *     the element at queue_notify_off * stride, a product of a 16-bit and a 32-bit value taken
 *     in 64 bits, 2-byte aligned and its 2 bytes inside the notify region (else ERX_EINVAL);
 *   INSTALL of each queue, the caller's install plan, whose ready (queue_enable) is its last
 *     write;
 *   DRIVER_OK.
 *
 * A vector that reads back other than written, ERX_VIRTIO_MSI_NO_VECTOR among them, refuses
 * with ERX_ENOTSUP (4.1.5.1.2.2). Every refusal after the reset writes FAILED over the status
 * reached and ends with it, so the device stays unusable until the next negotiation resets it.
 */

#ifndef ERX_DEVICE_VIRTIO_TRANSPORT_H
#define ERX_DEVICE_VIRTIO_TRANSPORT_H

#include <stdbool.h>
#include <stdint.h>

typedef enum erx_virtio_transport_kind {
	ERX_VIRTIO_TRANSPORT_MMIO,
	ERX_VIRTIO_TRANSPORT_PCI,
} erx_virtio_transport_kind_t;

/*
 * The registers a negotiation reaches, by meaning. Each transport's table gives a closed set
 * of them: virtio-mmio every one up to QUEUE_SIZE but CONFIG_VECTOR; virtio-pci every one but
 * VERSION (erx_virtio_transport_reaches).
 */
typedef enum erx_virtio_register {
	ERX_VIRTIO_REG_VERSION,			/* mmio: version */
	ERX_VIRTIO_REG_STATUS,			/* status, device_status */
	ERX_VIRTIO_REG_DEVICE_FEATURE_SEL,
	ERX_VIRTIO_REG_DEVICE_FEATURE,
	ERX_VIRTIO_REG_DRIVER_FEATURE_SEL,
	ERX_VIRTIO_REG_DRIVER_FEATURE,
	ERX_VIRTIO_REG_QUEUE_SEL,
	ERX_VIRTIO_REG_QUEUE_READY,		/* queue_ready, queue_enable */
	ERX_VIRTIO_REG_QUEUE_SIZE,		/* the largest: queue_num_max, queue_size */
	ERX_VIRTIO_REG_CONFIG_VECTOR,		/* pci: config_msix_vector */
	ERX_VIRTIO_REG_QUEUE_VECTOR,		/* pci: queue_msix_vector */
	ERX_VIRTIO_REG_QUEUE_NOTIFY_OFF,	/* pci: queue_notify_off */
} erx_virtio_register_t;

typedef enum erx_virtio_transport_op {
	ERX_VIRTIO_OP_READ,		/* read `reg`; answer the word read */
	ERX_VIRTIO_OP_WRITE,		/* write `value` to `reg`; answer 0 */
	ERX_VIRTIO_OP_RESET_QUEUES,	/* the device holds no chain: end every queue's; answer 0 */
	ERX_VIRTIO_OP_TABLE,		/* pci: write the MSI-X table from the route; answer an ERX_ status */
	ERX_VIRTIO_OP_PAUSE,		/* pci: answer `reset`, raise bus mastering, then answer 0 */
	ERX_VIRTIO_OP_INSTALL,		/* install queues[queue]; answer an ERX_ status */
	ERX_VIRTIO_OP_DONE,		/* the end: `status`, and `accepted` when it is ERX_OK */
} erx_virtio_transport_op_t;

/* The status register's bits, from its fields in the transport's table. */
typedef struct erx_virtio_status_bits {
	uint64_t	acknowledge;
	uint64_t	driver;
	uint64_t	features_ok;
	uint64_t	driver_ok;
	uint64_t	failed;
} erx_virtio_status_bits_t;

/* A queue the negotiation installs: its number and size, the caller's; its doorbell, the core's. */
typedef struct erx_virtio_transport_queue {
	uint32_t	index;
	uint32_t	size;
	uint64_t	doorbell;	/* pci: its element's offset in the notify region; mmio: 0 */
} erx_virtio_transport_queue_t;

typedef struct erx_virtio_transport_args {
	erx_virtio_transport_kind_t	kind;
	erx_virtio_status_bits_t	bits;
	uint64_t			wanted;		/* the device type's features the driver wants */
	uint16_t			vector;		/* pci: the route's MSI-X entry */
	uint64_t			notify_length;	/* pci: the notify region's bytes */
	uint32_t			notify_stride;	/* pci: its notify_off_multiplier */
} erx_virtio_transport_args_t;

typedef struct erx_virtio_transport {
	/* The next access: */
	erx_virtio_transport_op_t	op;
	erx_virtio_register_t		reg;
	uint64_t			value;
	uint32_t			queue;		/* INSTALL's queue, an index into `queues` */
	/* The end's: */
	int				status;
	uint64_t			accepted;
	/* The machine's own: */
	erx_virtio_transport_args_t	args;
	erx_virtio_transport_queue_t	*queues;
	uint32_t			count;
	uint32_t			step;		/* where in the sequence */
	uint32_t			at;		/* the feature word or queue the step is on */
	uint64_t			device_status;	/* the status bits written since the reset */
	uint64_t			offered;
} erx_virtio_transport_t;

/*
 * The first step over the `count` queues at `queues`, which stay the caller's for the whole
 * negotiation and whose doorbells the core writes.
 */
void	erx_virtio_transport_begin(erx_virtio_transport_t *transport, const erx_virtio_transport_args_t *args,
	    erx_virtio_transport_queue_t *queues, uint32_t count);
/* The next step, given the answer to the last. */
void	erx_virtio_transport_step(erx_virtio_transport_t *transport, uint64_t answer);
/* Whether a transport's table gives `reg`: the closed set a negotiation over it may reach. */
bool	erx_virtio_transport_reaches(erx_virtio_transport_kind_t kind, erx_virtio_register_t reg);

#endif /* ERX_DEVICE_VIRTIO_TRANSPORT_H */
