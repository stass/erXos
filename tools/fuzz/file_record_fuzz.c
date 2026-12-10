/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The file record's C decoder (liberx/erx_file_record.c) over hostile bytes:
 * the input's first byte picks the form, its low bit the caller's or the
 * owner's; the rest is a head, its operation's size, and a slot that ends
 * at the word that holds the input's end, as the decoder reads a slot in
 * whole words, so a read past the head, its sizes or the slot is a
 * sanitizer report. A record it takes is written back and must be exactly
 * the bytes it took, and the bytes after its tail are decoded as a reply to
 * it, whose sizes must lie within what it was handed.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_record.h>

/* A slot buffer for n bytes: at least one byte, rounded up to whole words, as the decoder reads a slot. */
#define	WORDS(n)	((size_t)(n) == 0 ? 8 : ((size_t)(n) + 7) & ~(size_t)7)

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

static erx_file_record_t record;
static erx_file_reply_t reply;
/* The bytes the decoder copies out of the record's and the reply's tails. */
static uint8_t record_copy[ERX_FILE_COPY_MAX], reply_copy[ERX_FILE_COPY_MAX];
static uint8_t back_head[ERX_FILE_HEAD_MAX];
static uint8_t back_tail[1 << 17];

/*
 * The bytes after a decoded record's tail as a reply to it: a head of the
 * size its status gives, in a buffer that ends where the head ends, and the
 * rest its slot, which ends at its last word, so a read past either is a sanitizer report.
 */
static void
reply_to(const uint8_t *b, size_t len)
{
	size_t head_len;
	uint8_t *head, *slot;

	if (len < ERX_FILE_STATUS_BYTES)
		return;
	head_len = erx_file_reply_head_size(&record, (int32_t)(b[0] | b[1] << 8 | b[2] << 16 | (uint32_t)b[3] << 24));
	if (head_len > len)
		return;
	head = malloc(head_len);
	slot = malloc(WORDS(len - head_len));
	if (head == NULL || slot == NULL)
		abort();
	memcpy(head, b, head_len);
	memcpy(slot, b + head_len, len - head_len);
	if (erx_file_reply_decode(&record, head, head_len, slot, len - head_len, reply_copy, &reply) &&
	    (reply.size != head_len || reply.tail.len > len - head_len || reply.tail.copied > ERX_FILE_COPY_MAX))
		abort();
	free(head);
	free(slot);
}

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
	slot = malloc(WORDS(slot_len));
	if (head == NULL || slot == NULL)
		abort();
	memcpy(head, data, head_len);
	memcpy(slot, data + head_len, slot_len);
	if (erx_file_record_decode(form, head, head_len, slot, slot_len, record_copy, &record)) {
		if (record.tail.len > slot_len || record.tail.copied > ERX_FILE_COPY_MAX ||
		    !erx_file_record_write(&record, slot, back_head, back_tail, sizeof(back_tail)) ||
		    memcmp(back_head, head, head_len) != 0 || memcmp(back_tail, slot, record.tail.len) != 0)
			abort();
		reply_to(slot + record.tail.len, slot_len - record.tail.len);
	}
	free(head);
	free(slot);
	return (0);
}
