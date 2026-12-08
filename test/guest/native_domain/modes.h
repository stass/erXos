/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef TEST_GUEST_NATIVE_DOMAIN_MODES_H
#define TEST_GUEST_NATIVE_DOMAIN_MODES_H

/* What program.c ends with: a halt, or a boot page that does not read as a domain's. */
#define HALT_STATUS	42
#define BAD_PAGE_STATUS	13
/* "code:": a refused step of the code object check ends with CODE_STATUS plus its number. */
#define CODE_STATUS	60
/* "space": a domain's erx_space_create_domain not refused (plus 2 when it made a space), or no grant or gate (plus 1). */
#define SPACE_STATUS	80
/*
 * "own_budget": no gate to ask with (plus 1), ERX_CAP_SELF as a budget admitted for a
 * sub-space (plus 2), or the installed budget answering otherwise than its SPACES says (plus 3).
 */
#define OWN_BUDGET_STATUS	90
/* "slots": a slot holding a kind of slot_probe.h's slot_kind_t, plus the kind, plus the slot shifted by SLOTS_SHIFT. */
#define SLOTS_STATUS	100
#define SLOTS_SHIFT	8
/* "code:" and the 16 lower-case hex digits of the copy the root writes into the boot page. */
#define CODE_WORD	"code:"
#define CODE_DIGITS	16

/* What the release's one file, release.txt, begins with. */
#define RELEASE_TEXT	"erx native_domain release"

#endif /* TEST_GUEST_NATIVE_DOMAIN_MODES_H */
