/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Answers test/host/bcm2711_pins_test.rb's requests to kernel/core/bcm2711_pins.c, one a
 * line: "plan W0 W1 W2 W3 W4 W5 [pull P0 P1 P2 P3] G:A[:P] ..." with the six GPFSEL words
 * as read in hex, optionally the four GPIO_PUP_PDN_CNTRL words after `pull` (zero without
 * it), and each row's pin, alternate and pin_pull value (keep when absent). The answer is
 * "plan", or "refused" for a plan the core refuses, then the six GPFSEL words after it and,
 * when the request named them, `pull` and the four pull words after it.
 */

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/core/bcm2711_pins.h"

int
main(void)
{
	char request[512];

	while (fgets(request, sizeof(request), stdin) != NULL) {
		erx_mf_pin_t rows[ERX_BCM2711_PINS_ROWS_MAX + 2];
		erx_bcm2711_pins_words_t words = { { 0 }, { 0 } };
		size_t count = 0, fsel = 0, pull = 0;
		bool pulls = false;
		char *word = strtok(request, " \n");

		if (word == NULL || strcmp(word, "plan") != 0) {
			printf("unknown request\n");
			continue;
		}
		while ((word = strtok(NULL, " \n")) != NULL) {
			unsigned gpio, alternate, value = ERX_PIN_PULL_KEEP;

			if (strcmp(word, "pull") == 0)
				pulls = true;
			else if (strchr(word, ':') == NULL && pulls && pull < ERX_BCM2711_PINS_PULL_REGISTERS)
				words.pull[pull++] = (uint32_t)strtoul(word, NULL, 16);
			else if (strchr(word, ':') == NULL && !pulls && fsel < ERX_BCM2711_PINS_FSEL_REGISTERS)
				words.fsel[fsel++] = (uint32_t)strtoul(word, NULL, 16);
			else if (count < sizeof(rows) / sizeof(rows[0]) && sscanf(word, "%u:%u:%u", &gpio, &alternate, &value) >= 2)
				rows[count++] = (erx_mf_pin_t){ .pin = gpio, .function = ERX_PIN_FUNCTION_ALTERNATE,
				    .alternate = alternate, .pull = value };
		}
		fputs(erx_bcm2711_pins_plan(rows, count, &words) ? "plan" : "refused", stdout);
		for (uint32_t at = 0; at < ERX_BCM2711_PINS_FSEL_REGISTERS; at++)
			printf(" %08" PRIx32, words.fsel[at]);
		if (pulls) {
			printf(" pull");
			for (uint32_t at = 0; at < ERX_BCM2711_PINS_PULL_REGISTERS; at++)
				printf(" %08" PRIx32, words.pull[at]);
		}
		printf("\n");
	}
	return (0);
}
