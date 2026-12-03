/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Prints the line of x the prompt's printer gives for each row of
 * test/fixtures/hold_x_lines.txt on standard input, less its last column,
 * one line each (test/host/hold_x_test.rb).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <erx/core/hold_x.h>

#define FIELDS 6

static const erx_hold_unit_t *
unit_of(const char *letter)
{
	for (size_t i = 0; i < ERX_HOLD_UNITS; i++)
		if (letter[0] == erx_hold_units[i].letter && letter[1] == '\0')
			return (&erx_hold_units[i]);
	return (NULL);
}

static const char *
given(const char *field)
{
	return (strcmp(field, "-") == 0 ? NULL : field);
}

int
main(void)
{
	char row[1024];

	while (fgets(row, sizeof(row), stdin) != NULL) {
		char *field[FIELDS], *rest = row, line[ERX_HOLD_X_LINE_MAX + 1];
		uint8_t bytes[16];
		size_t length = 0;

		if (row[0] == '#')
			continue;
		for (size_t i = 0; i < FIELDS; i++)
			field[i] = strsep(&rest, "\t");
		if (rest == NULL)
			return (1);
		uint64_t address = strtoull(field[2], NULL, 16);
		if (strcmp(field[0], "unread") == 0) {
			erx_hold_x_unread(line, given(field[1]), address, field[3]);
		} else {
			const erx_hold_unit_t *unit = unit_of(field[0]);

			if (unit == NULL)
				return (1);
			for (const char *hex = field[3]; hex[0] != '\0' && length < sizeof(bytes); hex += 2) {
				char pair[3] = { hex[0], hex[1], '\0' };

				bytes[length++] = (uint8_t)strtoul(pair, NULL, 16);
			}
			erx_hold_x_line(line, unit, given(field[1]), address, bytes, length, given(field[4]),
			    given(field[5]) == NULL ? 0 : strtoull(field[5], NULL, 16));
		}
		puts(line);
	}
	return (0);
}
