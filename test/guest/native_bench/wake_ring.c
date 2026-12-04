/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The wake benchmark's ring of a doorbell, in the root and in the ringing task alike (wake.h). */

#include <stdint.h>

#include "liberx/backend/api.h"
#include "test/guest/native_bench/nullcall.h"
#include "test/guest/native_bench/wake.h"

int
wake_ring(uint64_t bell)
{
#ifdef ERX_BENCH_SEED_TRIGGER_REQUEST
	if (nullcall_refusal() != ERX_EINVAL)
		return (ERX_EPROTO);
#endif
	return (erx_irq_trigger(bell));
}
