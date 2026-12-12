/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Slices of the boot archive, erx_mem_copy, and erx_release_entry asked of the
 * service (docs/design-fiasco.md, "The call table"). A slice is a memory object over
 * a run of whole archive entries whose pages are the archive's own, so a map of it
 * reads the archive's bytes (vm.c); its record keeps the run, from which a task's
 * erx_release_entry is answered, since a task holds no index. Only the service thread
 * runs these bodies, one at a time; the root's first thread makes the entries' kept
 * slices (erx_fiasco_slice_image) before the service thread starts. The root's file verdicts (verdict.h) are kept here:
 * the bodies read them, the release entry's check and a program entry's map set them, and
 * erx_fiasco_image_check, which a root thread runs before its image map, sets them in
 * that thread.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "blake3/blake3.h"
#include "erx/abi.h"
#include "erx/pack.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/object_impl.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/slice.h"
#include "liberx/backend/fiasco/slice_impl.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/verdict.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/vm_impl.h"

#define SLICE_PAGE_MASK		((uint64_t)ERX_PAGE_SIZE - 1)
/* A domain release's files lie under domains/<name>/, which a task's paths come without. */
#define SLICE_DOMAINS		"domains/"
#define SLICE_DOMAINS_LENGTH	(sizeof(SLICE_DOMAINS) - 1)

/*
 * What a slice's create hands the fill of its record; record, when not NULL, takes the
 * record's index, which the root's own create keeps without a lookup of its handle.
 */
typedef struct slice_fill {
	uintptr_t	window;		/* the root's address of the run's first page */
	uint64_t	size;
	uint32_t	first, count;
} slice_fill_t;

static int	slice_run(const erx_fiasco_image_slice_view_t *, slice_fill_t *);
static bool	slice_holds_image(const slice_fill_t *);
static int	slice_fill(uint32_t, const void *);
static size_t	slice_prefix(const uint8_t *, size_t);

/* The service's hasher for a task's file check: large for its stack, and one body runs at a time. */
static erx_blake3_ctx_t slice_hasher;
/* Which archive files have passed their check, for every thread of the root. */
static erx_fiasco_verdicts_t slice_verdicts;

int
erx_fiasco_slice_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_image_slice_view_t *request,
    const erx_fiasco_arg_budget_t *budget, const erx_fiasco_arg_memory_t *image, uint64_t *slice)
{
	slice_fill_t fill;
	int status;

	if (erx_fiasco_arg_memory_record(image) != NULL)
		return (ERX_ETYPE);
	if (erx_fiasco_task_archive() == NULL)
		return (ERX_ENOTSUP);
	status = slice_run(request, &fill);
	/* An image entry's one slice is erx_image_map's, which no revoke of another may reach. */
	if (status == ERX_OK && slice_holds_image(&fill))
		status = ERX_ERANGE;
	if (status != ERX_OK)
		return (status);
	return (erx_fiasco_object_create(caller, ERX_KIND_IMAGE_SLICE, budget, slice_fill, &fill, slice));
}

/*
 * A root thread's check of the image entry its map names by archive index (the domain
 * library's runtime image), in that thread, before the request: the file's hash, its
 * padding and the image layout erx_pack_file_check reads, since the map shows its pages
 * as they are. The service makes the entry's slice only from the verdict this leaves,
 * so the one thread that serves every task never hashes a runtime image. Any other map
 * has nothing to check here, and the service answers it.
 */
int
erx_fiasco_image_check(uint64_t image, uint64_t entry)
{
	const erx_pack_view_t *const archive = erx_fiasco_task_archive();
	erx_blake3_ctx_t hasher;
	erx_pack_entry_t file;

	if (image != ERX_CAP_NULL || archive == NULL || entry >= archive->header.nentries ||
	    !erx_pack_entry_at(archive, (uint32_t)entry, &file) || file.kind != ERX_ENTRY_IMAGE)
		return (ERX_OK);
	return (erx_fiasco_verdict_check(&slice_verdicts, archive, (uint32_t)entry, &hasher));
}

/*
 * A program entry's verdict the service takes here, with its own hasher, as for a task's
 * erx_release_entry check; an image entry's the root's thread took before its request
 * (erx_fiasco_image_check), and the service only reads it.
 */
int
erx_fiasco_slice_code(uint32_t entry, erx_entry_kind_t kind, uint32_t object)
{
	int status = ERX_ECORRUPT;

	if (kind == ERX_ENTRY_PROGRAM)
		status = erx_fiasco_verdict_check(&slice_verdicts, erx_fiasco_task_archive(), entry, &slice_hasher);
	else if (erx_fiasco_verdict_good(&slice_verdicts, entry))
		status = ERX_OK;
	if (status != ERX_OK)
		return (status);
	erx_fiasco_vm_slice_code(object);
	return (ERX_OK);
}

/*
 * The slice is the root's and its one handle goes at once: it is kept
 * (erx_fiasco_object_keep), and with no handle no destroy can name it. The keep comes
 * before the close, which would otherwise end an object with no reference. The root's
 * budget is never destroyed, so no budget's walk ends it either. The create gives the
 * record, so nothing looks the new handle up.
 */
int
erx_fiasco_slice_image(uint32_t entry, uint32_t *object)
{
	const erx_fiasco_image_slice_view_t request = { .caller = ERX_FIASCO_TASK_ROOT, .first = entry, .count = 1 };
	slice_fill_t fill;
	uint64_t handle;
	int status;

	status = slice_run(&request, &fill);
	if (status == ERX_OK)
		status = erx_fiasco_object_root_make(ERX_KIND_IMAGE_SLICE, slice_fill, &fill, &handle, object);
	if (status != ERX_OK)
		return (status);
	erx_fiasco_object_keep(*object);
	(void)erx_fiasco_object_root_close(handle);
	return (ERX_OK);
}

/*
 * The fill of a run of entries. The run covers its entries' pages: erx_pack_open checked that each run starts on a
 * page inside the archive, whose size is whole pages, so the last run's end rounded up
 * stays inside it too.
 */
static int
slice_run(const erx_fiasco_image_slice_view_t *request, slice_fill_t *fill)
{
	const erx_pack_view_t *const archive = erx_fiasco_task_archive();
	erx_pack_entry_t first, last;
	uint64_t end;

	if (request->count == 0 || request->first >= archive->header.nentries ||
	    request->count > archive->header.nentries - request->first ||
	    !erx_pack_entry_at(archive, (uint32_t)request->first, &first) ||
	    !erx_pack_entry_at(archive, (uint32_t)(request->first + request->count - 1), &last))
		return (ERX_ERANGE);
	if (__builtin_add_overflow(last.data_off, last.data_size, &end) ||
	    __builtin_add_overflow(end, SLICE_PAGE_MASK, &end))
		return (ERX_ERANGE);
	end &= ~SLICE_PAGE_MASK;
	/* A run of empty files has no page of its own to map. */
	if (end <= first.data_off || (first.data_off & SLICE_PAGE_MASK) != 0 ||
	    ((uintptr_t)archive->bytes & SLICE_PAGE_MASK) != 0)
		return (ERX_ERANGE);
	*fill = (slice_fill_t){ .window = (uintptr_t)archive->bytes + (uintptr_t)first.data_off,
	    .size = end - first.data_off, .first = (uint32_t)request->first, .count = (uint32_t)request->count };
	return (ERX_OK);
}

/* Whether the run holds an image entry; slice_run read each end of it, so each entry is there. */
static bool
slice_holds_image(const slice_fill_t *fill)
{
	erx_pack_entry_t entry;

	for (uint32_t index = fill->first; index - fill->first < fill->count; index++)
		if (erx_pack_entry_at(erx_fiasco_task_archive(), index, &entry) && entry.kind == ERX_ENTRY_IMAGE)
			return (true);
	return (false);
}

static int
slice_fill(uint32_t object, const void *request)
{
	const slice_fill_t *const fill = request;

	return (erx_fiasco_vm_slice_create(object, fill->window, fill->size, fill->first, fill->count));
}

/*
 * A copy's dst was admitted through an entry holding WRITE and a supply's through one
 * holding SUPPLY; each src through one holding READ.
 */
int
erx_fiasco_mem_copy_body(const erx_fiasco_mem_copy_view_t *request, const erx_fiasco_arg_memory_t *dst,
    const erx_fiasco_arg_memory_t *src, uint64_t *done)
{
	*done = request->done;
	return (erx_fiasco_vm_object_copy(*erx_fiasco_arg_memory_record(dst), request->dst_offset,
	    *erx_fiasco_arg_memory_record(src), request->src_offset, request->len, done));
}

int
erx_fiasco_mem_supply_body(const erx_fiasco_mem_copy_view_t *request, const erx_fiasco_arg_memory_t *dst,
    const erx_fiasco_arg_memory_t *src, uint64_t *done)
{
	*done = request->done;
	return (erx_fiasco_vm_object_supply(*erx_fiasco_arg_memory_record(dst), request->dst_offset,
	    *erx_fiasco_arg_memory_record(src), request->src_offset, request->len, done));
}

/*
 * The entry's numbers in the reply and its path's piece in the caller's public UTCB.
 * The offset counts from the slice's first byte, where the task mapped it; the file
 * check is the root's verdict, erx_pack_file_check's, the one the root's
 * erx_release_check makes, so a file already checked is not hashed again.
 */
int
erx_fiasco_release_entry_body(const erx_fiasco_caller_t *caller, const erx_fiasco_release_entry_view_t *request,
    const erx_fiasco_arg_memory_t *release, erx_fiasco_reply_t *reply)
{
	const erx_pack_view_t *const archive = erx_fiasco_task_archive();
	erx_fiasco_thread_record_t *const record = erx_fiasco_task_record(caller->task, caller->thread);
	erx_pack_entry_t base, entry;
	const uint8_t *path;
	size_t length, prefix, relative;
	uint32_t first, count, index;
	int status;

	if (record == NULL || archive == NULL || request->check > 1)
		return (ERX_EINVAL);
	status = erx_fiasco_vm_slice_entries(*erx_fiasco_arg_memory_record(release), &first, &count);
	if (status != ERX_OK)
		return (status);
	if (request->index >= count)
		return (ERX_ERANGE);
	index = first + (uint32_t)request->index;
	if (!erx_pack_entry_at(archive, first, &base) || !erx_pack_entry_at(archive, index, &entry) ||
	    !erx_pack_path_at(archive, index, &path, &length))
		return (ERX_ERANGE);
	prefix = slice_prefix(path, length);
	relative = length - prefix;
	if (request->piece > relative)
		return (ERX_ERANGE);
	if (request->check == 1) {
		status = erx_fiasco_verdict_check(&slice_verdicts, archive, index, &slice_hasher);
		if (status != ERX_OK)
			return (status);
	}
	for (size_t done = 0; done < ERX_UTCB_BYTES_MAX && request->piece + done < relative;
	    done += sizeof(uint64_t)) {
		const size_t left = relative - (size_t)request->piece - done;
		uint64_t word = 0;

		__builtin_memcpy(&word, path + prefix + request->piece + done, left < sizeof(word) ? left : sizeof(word));
		(void)erx_utcb_mr_store(&record->utcb, done / sizeof(word), word);
	}
	reply->first = entry.data_size;
	reply->second = entry.data_off - base.data_off;
	reply->third = relative;
	reply->fourth = entry.kind;
	return (ERX_OK);
}

/*
 * The length of a path's domains/<name>/ prefix, or 0 for a path under no such name:
 * the name has at least one byte, and something follows its slash.
 */
static size_t
slice_prefix(const uint8_t *path, size_t length)
{
	if (length <= SLICE_DOMAINS_LENGTH)
		return (0);
	for (size_t cursor = 0; cursor < SLICE_DOMAINS_LENGTH; cursor++)
		if (path[cursor] != (uint8_t)SLICE_DOMAINS[cursor])
			return (0);
	for (size_t cursor = SLICE_DOMAINS_LENGTH + 1; cursor + 1 < length; cursor++)
		if (path[cursor] == '/')
			return (cursor + 1);
	return (0);
}
