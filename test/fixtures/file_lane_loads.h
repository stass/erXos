/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef FILE_LANE_LOADS_H
#define FILE_LANE_LOADS_H

/*
 * Forced into every source of the record lane's host test
 * (test/host/erx_file_lane_test.rb) with -include: each atomic load
 * of a 64-bit word goes through the driver's file_lane_load, which counts the loads of each word
 * of a lane while a call runs, so the driver can hold the lane reader to
 * one load of each word for each decision.
 */

#include <stdatomic.h>
#include <stdint.h>

uint64_t	file_lane_load(const _Atomic uint64_t *, memory_order);

#undef atomic_load_explicit
#define atomic_load_explicit(object, order)					\
	_Generic((object),							\
	    const _Atomic uint64_t *: file_lane_load((const _Atomic uint64_t *)(object), (order)),	\
	    _Atomic uint64_t *: file_lane_load((const _Atomic uint64_t *)(object), (order)),	\
	    default: __c11_atomic_load((object), (order)))

#endif /* !FILE_LANE_LOADS_H */
