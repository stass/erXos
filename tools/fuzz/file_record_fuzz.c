/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The file record's C decoder (liberx/erx_file_record.c) over hostile bytes:
 * the input's first byte picks the form, its low bit the caller's or the
 * owner's; the rest is a head, its operation's size, and a slot that ends
 * where the input ends, so a read past the head, its sizes or the slot is a
 * sanitizer report. A record it takes is written back and must be exactly
 * the bytes it took.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_record.h>

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

static erx_file_record_t record;
static uint8_t back_head[ERX_FILE_HEAD_MAX];
static uint8_t back_tail[1 << 17];

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	erx_file_form_t form;
	size_t head_len, slot_len;
	uint16_t number;
	uint8_t *head, *slot;

	if (size < 3)
		return (0);
	form = (data[0] & 1) ? ERX_FILE_OWNER : ERX_FILE_CALLER;
	data++;
	size--;
	number = (uint16_t)(data[0] | data[1] << 8);
	head_len = number >= 1 && number <= ERX_FILE_OP_MAX && erx_file_ops[number].number == number ?
	    erx_file_ops[number].size : 8;
	if (head_len > size || size - head_len > sizeof(back_tail))
		return (0);
	slot_len = size - head_len;
	head = malloc(head_len);
	slot = malloc(slot_len + 1);
	if (head == NULL || slot == NULL)
		abort();
	memcpy(head, data, head_len);
	memcpy(slot, data + head_len, slot_len);
	if (erx_file_record_decode(form, head, head_len, slot, slot_len, &record)) {
		if (record.tail > slot_len || record.copied > sizeof(record.copy) ||
		    !erx_file_record_write(&record, slot, back_head, back_tail, sizeof(back_tail)) ||
		    memcmp(back_head, head, head_len) != 0 || memcmp(back_tail, slot, record.tail) != 0)
			abort();
	}
	free(head);
	free(slot);
	return (0);
}
