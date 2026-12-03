/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The printer of a line of x (include/erx/core/hold_x.h). Every character
 * goes through one cursor that stops at the line's last byte, so no input
 * writes past ERX_HOLD_X_LINE_MAX bytes and the NUL.
 */

#include <erx/core/hold_x.h>

typedef struct {
	char *at;
	char *end;	/* the byte that holds the NUL */
} cursor_t;

static void
put(cursor_t *c, char ch)
{
	if (c->at < c->end)
		*c->at++ = ch;
}

static void
put_text(cursor_t *c, const char *text)
{
	for (; *text != '\0'; text++)
		put(c, *text);
}

static void
put_spaces(cursor_t *c, size_t n)
{
	for (size_t i = 0; i < n; i++)
		put(c, ' ');
}

/* value in digits lowercase hexadecimal digits, leading zeros kept. */
static void
put_hex(cursor_t *c, uint64_t value, unsigned digits)
{
	static const char hex[] = "0123456789abcdef";

	while (digits-- > 0)
		put(c, hex[(value >> (digits * 4)) & 0xf]);
}

/* value in as few lowercase hexadecimal digits as it needs, one at least. */
static void
put_hex_short(cursor_t *c, uint64_t value)
{
	unsigned digits = 1;

	while (digits < 16 && (value >> (digits * 4)) != 0)
		digits++;
	put_hex(c, value, digits);
}

/* The address as typed: its space and a colon when given, then 0x and 16 digits. */
static cursor_t
begin(char *line, const char *space, uint64_t address)
{
	cursor_t c = { .at = line, .end = line + ERX_HOLD_X_LINE_MAX };

	if (space != NULL) {
		put_text(&c, space);
		put(&c, ':');
	}
	put_text(&c, "0x");
	put_hex(&c, address, 16);
	put_spaces(&c, 2);
	return (c);
}

static size_t
end(char *line, cursor_t *c)
{
	*c->at = '\0';
	return ((size_t)(c->at - line));
}

static uint64_t
unit_value(const uint8_t *bytes, unsigned size)
{
	uint64_t value = 0;

	for (unsigned i = 0; i < size; i++)
		value |= (uint64_t)bytes[i] << (8 * i);
	return (value);
}

size_t
erx_hold_x_line(char *line, const erx_hold_unit_t *unit, const char *space, uint64_t address,
    const uint8_t *bytes, size_t length, const char *name, uint64_t offset)
{
	cursor_t c = begin(line, space, address);
	size_t units = length / unit->bytes;
	size_t width = 0;

	if (units > unit->per_line)
		units = unit->per_line;
	for (size_t i = 0; i < units; i++) {
		if (i > 0)
			put(&c, ' ');
		put_hex(&c, unit_value(bytes + i * unit->bytes, unit->bytes), unit->digits);
		width += (i > 0 ? 1u : 0u) + unit->digits;
	}
	switch (unit->beside) {
	case ERX_HOLD_BESIDE_TEXT:
		put_spaces(&c, unit->column - width);
		put_text(&c, "  |");
		for (size_t i = 0; i < units; i++)
			put(&c, bytes[i] >= 0x20 && bytes[i] <= 0x7e ? (char)bytes[i] : '.');
		put(&c, '|');
		break;
	case ERX_HOLD_BESIDE_SYMBOL:
		if (name != NULL && units > 0) {
			put(&c, ' ');
			put_text(&c, name);
			put_text(&c, "+0x");
			put_hex_short(&c, offset);
		}
		break;
	case ERX_HOLD_BESIDE_NOTHING:
		break;
	}
	return (end(line, &c));
}

size_t
erx_hold_x_unread(char *line, const char *space, uint64_t address, const char *why)
{
	cursor_t c = begin(line, space, address);

	put_text(&c, why);
	return (end(line, &c));
}
