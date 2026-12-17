/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The domain library as a native root test brings it up (library.c), shared by the
 * native_domain suite's root (guest.c) and the connect benchmark's
 * (test/guest/native_bench/connect.c): the view's storage, one built-in principal, the
 * view of the boot image's files, whose interpreter_runtime is a stand-in program, and
 * a request for a domain that runs it on a release of the image.
 */

#ifndef ERX_TEST_NATIVE_DOMAIN_LIBRARY_H
#define ERX_TEST_NATIVE_DOMAIN_LIBRARY_H

#include <stdint.h>

#include "erx/abi.h"
#include "erx/dom.h"
#include "erx/dom_lib.h"
#include "erx/pack.h"

#define DOMAINS		4u
#define CONNECTIONS	4u
#define PRINCIPAL	1u
#define MIB		(UINT64_C(1) << 20)

extern erx_dom_lib_t lib;
extern erx_dom_t domains[DOMAINS];
extern erx_dom_connection_t connections[CONNECTIONS];
extern erx_dom_principal_t principals[1];
extern erx_dom_code_t code[DOMAINS];
extern erx_dom_remains_t remains[2 * CONNECTIONS];
extern erx_dom_file_t files[ERX_PACK_ENTRIES_MAX];
/* The last request request_for wrote, which a caller may change before the create. */
extern erx_dom_spec_t request;
/* The release's entry in the boot image, ERX_DOMAIN_TEST_RELEASE's, which library_up finds. */
extern uint32_t release;
/* The id the next request takes. */
extern uint32_t next_id;

erx_runtime_limits_t	limits_default(void);
const char		*library_up(const erx_pack_view_t *pack, uint32_t program);
const erx_dom_spec_t	*request_for(const char *word, uint32_t connections);

#endif /* ERX_TEST_NATIVE_DOMAIN_LIBRARY_H */
