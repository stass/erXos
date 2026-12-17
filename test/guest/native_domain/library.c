/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The domain library as a native root test brings it up (library.h). */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "erx/abi.h"
#include "erx/dom.h"
#include "erx/dom_lib.h"
#include "erx/lane.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/launcher.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/time.h"
#include "test/guest/native_domain/library.h"

#ifndef ERX_DOMAIN_TEST_RELEASE
#error "the build passes the test release's path in the boot image"
#endif

#define LIBRARY_MEMORY	(UINT64_C(256) << 20)

erx_dom_t domains[DOMAINS];
erx_dom_connection_t connections[CONNECTIONS];
erx_dom_principal_t principals[1];
static erx_dom_principal_held_t principals_held[1];
static erx_dom_handles_t handles[DOMAINS];
erx_dom_code_t code[DOMAINS];
static erx_dom_link_handles_t links[CONNECTIONS];
erx_dom_remains_t remains[2 * CONNECTIONS];
static uint64_t remains_held[2 * CONNECTIONS];
erx_dom_file_t files[ERX_PACK_ENTRIES_MAX];
erx_dom_lib_t lib;
erx_dom_spec_t request;
uint32_t release;
uint32_t next_id = ERX_SYSTEM_DOMAIN_ID + 1;

/*
 * Every domain's and the principal's ceiling: a frame of the code protocol's
 * floor, below which an ERTS domain's code server ends it at its start
 * (erx_code_agent; docs/design-live.md, "The code server").
 */
erx_runtime_limits_t
limits_default(void)
{
	return ((erx_runtime_limits_t){ .max_frame = ERX_CODE_LOAD_MAX_FRAME_MIN, .max_message_heap = MIB, .funnel_depth = 64,
	    .exports = 64, .tmp = MIB, .overlay = MIB, .atoms = 65536, .foreign_atoms = 1024, .processes = 1024,
	    .peer_held = MIB, .peer_held_total = 4 * MIB });
}

/*
 * The library's view of the boot image's files: each entry's kind, flags and span, and
 * an image entry's manifest read by erx_dom_boot_image, as the system domain's boot
 * reads it, so the BeamAsm manifest's ERX_IMAGE_JIT is what makes its spaces JIT.
 */
static void
files_from(const erx_pack_view_t *pack, uint32_t program)
{
	erx_pack_entry_t entry;
	size_t head_len;

	for (uint32_t index = 0; index < pack->header.nentries && index < ERX_PACK_ENTRIES_MAX; index++) {
		if (!erx_pack_entry_at(pack, index, &entry))
			continue;
		files[index] = (erx_dom_file_t){ .kind = (uint8_t)entry.kind, .flags = (uint8_t)entry.flags,
		    .offset = entry.data_off, .size = entry.data_size };
		head_len = 0;
		if (entry.data_off <= pack->length)
			head_len = (size_t)(pack->length - entry.data_off < entry.data_size ?
			    pack->length - entry.data_off : entry.data_size);
		erx_dom_boot_image(&files[index], head_len == 0 ? NULL : pack->bytes + entry.data_off, head_len);
	}
	/* The stand-in program is an ELF file with no image manifest, which the test admits as an accepted image. */
	files[program].kind = ERX_ENTRY_IMAGE;
	files[program].image_ok = true;
}

/*
 * The view of one built-in principal, brought up as the root's library is, by
 * erx_dom_boot_up from a system page that names the system's group and the
 * time page, with the gate it makes bound to this thread, once the release
 * (ERX_DOMAIN_TEST_RELEASE) is found and the image's files read with program as
 * the domains' stand-in runtime. The view's interpreter_runtime is program: every
 * request runs it (dom_spec_request; docs/design-system.md, property 21), whatever
 * runtime the request names. NULL, or why it did not come up.
 */
const char *
library_up(const erx_pack_view_t *pack, uint32_t program)
{
	/* Every CPU, so that a BeamAsm domain can run on each. */
	const uint64_t cpus = erx_fiasco_cpus_online();
	const erx_grant_t share = { .quota_ns = ERX_QUOTA_NONE, .cpuset = cpus,
	    .capacity_mcpu = 1000 * (uint32_t)__builtin_popcountll(cpus), .slice_us = ERX_SLICE_MIN_US };
	erx_boot_info_t system_page = { .budget = { .raw = ERX_CAP_SELF },
	    .time_page = { .raw = erx_fiasco_time_object() } };

	if (erx_fiasco_launcher_find(pack, ERX_DOMAIN_TEST_RELEASE, &release) != ERX_OK)
		return ("erx: domain: no release\n");
	files_from(pack, program);
	principals[0] = (erx_dom_principal_t){ .number = PRINCIPAL, .memory = LIBRARY_MEMORY, .domains_max = DOMAINS,
	    .share = share, .default_limits = limits_default(), .ceiling_limits = limits_default(),
	    .ceiling_wall = LIBRARY_MEMORY };
	lib.view = (erx_dom_view_t){ .domains = domains, .max_domains = DOMAINS, .connections = connections,
	    .max_connections = CONNECTIONS, .remains = remains, .max_remains = 2 * CONNECTIONS,
	    .principals = principals, .nprincipals = 1, .files = files,
	    .nfiles = ERX_PACK_ENTRIES_MAX, .native_limits = limits_default(), .system_grant = share,
	    .system_lane = ERX_LANE_MIN, .interpreter_runtime = program, .next_connection = 1,
	    .system_space = ERX_FIASCO_TASK_ROOT };
	lib.handles = handles;
	lib.code = code;
	lib.links = links;
	lib.remains_held = remains_held;
	for (uint32_t row = 0; row < 2 * CONNECTIONS; row++)
		remains_held[row] = ERX_CAP_NULL;
	lib.host = "erxos";
	lib.host_len = 5;
	lib.cap_limit = 64;
#ifdef ERX_DOM_TEST_HOOKS
	lib.fail_step = UINT32_MAX;
#endif
	lib.held.principals = principals_held;
	if (erx_group_create(ERX_CAP_SELF, 0, &system_page.group.raw) != ERX_OK)
		return ("erx: domain: no system group\n");
	if (erx_dom_boot_up(&lib, &system_page, ERX_FIASCO_TASK_ROOT, cpus) != NULL)
		return ("erx: domain: the library's budget, group or gate was refused\n");
	if (erx_gate_bind(lib.held.gate, ERX_CAP_SELF_THREAD, 0) != ERX_OK)
		return ("erx: domain: no fault gate\n");
	return (NULL);
}

/*
 * A request for a domain whose program, the view's interpreter_runtime, does what
 * word says, with RELEASE and a connections quota.
 */
const erx_dom_spec_t *
request_for(const char *word, uint32_t connections)
{
	const size_t length = strlen(word) + 1;

	memset(&request, 0, sizeof(request));
	request.id = next_id++;
	request.principal = PRINCIPAL;
	request.release = release;
	request.release_files = 1;
	request.connections = connections;
	request.memory = 2 * MIB;
	request.outer = MIB;
	request.grant = (erx_grant_t){ .quota_ns = ERX_QUOTA_NONE, .cpuset = 1, .capacity_mcpu = 1000,
	    .slice_us = ERX_SLICE_MIN_US };
	request.lane = ERX_LANE_MIN;
	memcpy(request.strings, word, length);
	request.args_len = (uint32_t)length;
	request.name_len = 5;
	memcpy(request.name, "guest", 5);
	return (&request);
}
