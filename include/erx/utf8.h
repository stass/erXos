/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_UTF8_H
#define ERX_UTF8_H

#include <stdbool.h>
#include <stddef.h>

/*
 * True when the len bytes at text are well-formed UTF-8 (no overlong form,
 * surrogate or value past Unicode's end) and hold no NUL: the text a path,
 * a name or a link's text must be.
 */
bool	erx_utf8_text_valid(const char *text, size_t len);

#endif /* ERX_UTF8_H */
