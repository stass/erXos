/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root service's decoder, pure. Each request's word count is the size of its
 * layout in abi/erx_abi.txt, which the wire's generator emits (generated/wire.h) and the
 * stub sends, so the two cannot disagree. In order: a label naming no live task is
 * dropped; a fault is not a request; a number the wire does not declare, a word count
 * other than its layout's and a thread index past the table are ERX_EINVAL.
 */

#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/service_wire.h"

erx_fiasco_wire_decoded_t
erx_fiasco_wire_decode(const erx_fiasco_wire_input_t *input)
{
	erx_fiasco_wire_decoded_t decoded = { .kind = ERX_FIASCO_WIRE_REFUSE, .status = ERX_EINVAL };
	const uint64_t task = input->label >> ERX_FIASCO_WIRE_LABEL_SHIFT;
	uint32_t expected;

	if (task > UINT32_MAX || !input->task_live((uint32_t)task)) {
		decoded.kind = ERX_FIASCO_WIRE_DROP;
		return (decoded);
	}
	decoded.task = (uint32_t)task;

	if (input->tag_label == ERX_FIASCO_WIRE_PAGE_FAULT) {
		if (input->words == ERX_FIASCO_WIRE_PAGE_FAULT_WORDS)
			decoded.kind = ERX_FIASCO_WIRE_FAULT_PAGE;
		return (decoded);
	}
	if (input->tag_label == ERX_FIASCO_WIRE_EXCEPTION) {
		if (input->words == ERX_FIASCO_WIRE_EXCEPTION_WORDS)
			decoded.kind = ERX_FIASCO_WIRE_FAULT_EXCEPTION;
		return (decoded);
	}
	expected = erx_fiasco_wire_words(input->tag_label);
	if (expected == 0 || input->words != expected || input->mr[0] >= ERX_FIASCO_TASK_THREADS)
		return (decoded);

	decoded.kind = ERX_FIASCO_WIRE_REQUEST;
	decoded.status = ERX_OK;
	decoded.call = (uint32_t)input->tag_label;
	decoded.caller = (uint32_t)input->mr[0];
	for (uint32_t index = 0; index < expected; index++)
		decoded.request[index] = input->mr[index];
	return (decoded);
}
