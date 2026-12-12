/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The lane port driver's allowance and counts (erx_lane_drv.c).
 */

#ifndef ERX_LANE_DRV_H
#define ERX_LANE_DRV_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"

/*
 * The frames one run of a connection port's input task takes before it reschedules itself,
 * -erx lane_batch; the default keeps a run of small frames within a scheduler's reduction slice
 * (docs/design-runtime.md, "Risks and open questions": E-D1 measures it).
 */
#define ERX_LANE_BATCH_DEFAULT	64u
extern uint32_t erx_lane_batch;

/*
 * -erx test_lane_hold, a test's switch, off by default: port_control 4 may then hold the
 * ring of one of this domain's lane ports (erx_lane_drv.c, control_hold).
 */
extern bool erx_lane_test_hold;

/*
 * The runtime's -erx flags among the emulator flags, before "--": "-erx lane_batch N" and
 * "-erx test_lane_hold". Takes each from argv, which keeps the rest in order and ends in
 * NULL. false for an -erx flag it does not know or a value out of range, and the runtime
 * does not start.
 */
bool erx_lane_flags(int *argc, char **argv);

struct _erl_drv_port;

/*
 * setnode's step for the port pp it makes the controller of a connection whose serial the
 * entry took when it went pending; nothing for a port that is not a lane port. A lane
 * port it gives the port the serial, so its funnel's lookups and its holders are on this
 * connection, writes the boot exports on the system connection, before the kick that
 * starts its reading, and sets *peer to the peer id the port opened with, the one source
 * of the entry's creation. Under the entry's write lock, with the port locked.
 */
void erx_lane_connect(struct _erl_drv_port *pp, uint64_t serial, uint32_t *peer);

/*
 * The bytes of answers a connection's entry may hold unsent (exits, DOWNs, unlink acks and
 * spawn replies it sends with no sending process, which ignore the busy limit) before a
 * frame that can be answered ends the port with erx_lane_answers_unread: a peer that asks
 * and never reads its answers. As much as ERTS's busy limit lets senders queue.
 */
#define ERX_LANE_ANSWERS_MAX	(1u << 20)

/*
 * What port_control(Port, 0, []) reports: one 64-bit word for each lane_count of
 * abi/erx_abi.txt, at its value's index, which is the one source of their order and meaning.
 */
#define ERX_LANE_COUNTS	((size_t)ERX_LANE_COUNT_VALUE_MAX + 1)

#endif /* ERX_LANE_DRV_H */
