/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_CORE_HOLD_X_H
#define ERX_CORE_HOLD_X_H

/*
 * The lines of x (docs/design-debugger.md, "The lines of x"), which a held
 * machine's prompt and the host's tool print alike: the unit table is
 * abi/kernel.txt's unit rows (erx/core/abi_hold_commands.h), and one golden
 * file holds both printers to the same lines (test/host/hold_x_test.rb).
 * The printer is a pure function of what the prompt read and named; it reads
 * no memory of the target, and every line it writes fits in
 * ERX_HOLD_X_LINE_MAX bytes and its NUL, whatever it is passed.
 */

#include <stddef.h>
#include <stdint.h>

#include <erx/core/abi_hold_commands.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * The line of the units at address, which the prompt read: length bytes, a
 * whole number of units, all inside the unit's aligned block of span bytes,
 * in the machine's byte order, which is little-endian. space is NULL for a
 * kernel virtual address, or the word typed before the colon (p, root or
 * cpuN). name is the function a symbol unit's value lies in, or NULL when
 * the value is in none, and offset the value's offset into it; a name is
 * printable ASCII of at most ERX_HOLD_SYMBOL_NAME_MAX bytes, as the symbol
 * table keeps it. Writes the line and its NUL to line, which holds
 * ERX_HOLD_X_LINE_MAX + 1 bytes, and returns the line's length.
 */
size_t erx_hold_x_line(char *line, const erx_hold_unit_t *unit, const char *space, uint64_t address,
    const uint8_t *bytes, size_t length, const char *name, uint64_t offset);

/*
 * The line that ends x at the first address it could not read: the address,
 * two spaces and why, which is "not mapped" or "not memory".
 */
size_t erx_hold_x_unread(char *line, const char *space, uint64_t address, const char *why);

#ifdef __cplusplus
}
#endif

#endif /* ERX_CORE_HOLD_X_H */
