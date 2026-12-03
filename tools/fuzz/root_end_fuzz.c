/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The decoding of the root's request for a reset after its record
 * (kernel/core/machine_stop.c, docs/design-debugger.md, "On Fiasco"): whatever the
 * word count, cause and address, a request is taken only at four words with one of
 * the root's three causes, and a record it keeps is the request's own address, not
 * zero, aligned for the crash buffer and with its last byte in the address space.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

#include "erx/core/crash.h"
#include "erx/core/machine_stop.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

static uint64_t
take(const uint8_t **data, size_t *length, size_t bytes)
{
	uint64_t value = 0;

	for (size_t i = 0; i < bytes && *length > 0; i++, (*data)++, (*length)--)
		value |= (uint64_t)**data << (8 * i);
	return (value);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t length)
{
	const uint32_t words = (uint32_t)take(&data, &length, 4);
	const uint64_t cause = take(&data, &length, 8);
	const uint64_t record = take(&data, &length, 8);
	const erx_stop_root_end_t end = erx_machine_stop_root_end(words, cause, record);

	if (end.cause == 0) {
		if (end.record != 0)
			abort();
		return (0);
	}
	if (words != ERX_FIASCO_PFC_SHUTDOWN_RECORD_WORDS || end.cause != cause ||
	    (cause != ERX_CRASH_CAUSE_FAULT && cause != ERX_CRASH_CAUSE_HALT && cause != ERX_CRASH_CAUSE_WATCHDOG))
		abort();
	if (end.record != 0 && (end.record != record || end.record % ERX_CRASH_BUFFER_ALIGN != 0 ||
	    end.record > UINT64_MAX - (ERX_CRASH_SIZE - 1)))
		abort();
	return (0);
}
