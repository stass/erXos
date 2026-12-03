/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Answers test/host/bcm2711_pins_test.rb's requests to the root's on-board pin shim,
 * liberx/backend/fiasco/bcm2711_pins.c, over a stand-in of the pin controller's register
 * block in memory, one a line: "apply LEN W0 W1 W2 W3 W4 W5 [pull P0 P1 P2 P3] G:A[:P] ..."
 * with the window's length in bytes, the six GPFSEL words the block holds in hex, optionally
 * the four GPIO_PUP_PDN_CNTRL words after `pull` (zero without it), and each row's pin,
 * alternate and pin_pull value (keep when absent). The answer is the shim's outcome, "set",
 * "refused" or "mismatch", then the six GPFSEL words the block holds after and, when the
 * request named them, `pull` and the four pull words. It keeps one row more than the core
 * takes and hands the shim the true count, so a request of too many rows reaches the shim
 * whole and not as the prefix the core would accept.
 */

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/core/bcm2711_pins.h"
#include "erx/hw/bcm2711_gpio.h"
#include "liberx/backend/fiasco/bcm2711_pins.h"
#include "liberx/backend/fiasco/vm_device_impl.h"

/* The stand-in block: the SVD's, GPFSEL0 at word 0 and PUP_PDN0 at byte 0xe4 (Table 63). */
#define BLOCK_WORDS	(ERX_BCM2711_GPIO_BLOCK_SIZE / sizeof(uint32_t))
#define PULL_WORD	(0xe4u / sizeof(uint32_t))

/* The shim's mapping step, which the requests never reach: they hand the block to the apply step. */
int
erx_fiasco_vm_device_page(uint64_t page, uintptr_t *window)
{
	(void)page;
	(void)window;
	return (ERX_ENOTSUP);
}

static const char *
outcome_name(erx_fiasco_board_pins_t outcome)
{
	switch (outcome) {
	case ERX_FIASCO_BOARD_PINS_SET:
		return ("set");
	case ERX_FIASCO_BOARD_PINS_REFUSED:
		return ("refused");
	case ERX_FIASCO_BOARD_PINS_MISMATCH:
		return ("mismatch");
	default:
		return ("unexpected");
	}
}

int
main(void)
{
	char request[512];

	while (fgets(request, sizeof(request), stdin) != NULL) {
		erx_mf_pin_t rows[ERX_BCM2711_PINS_ROWS_MAX + 1];
		uint32_t block[BLOCK_WORDS] = { 0 };
		erx_mmio_t device;
		size_t count = 0, fsel = 0, pull = 0;
		bool pulls = false;
		char *word = strtok(request, " \n");

		if (word == NULL || strcmp(word, "apply") != 0 || (word = strtok(NULL, " \n")) == NULL) {
			printf("unknown request\n");
			continue;
		}
		device.base = (volatile uint8_t *)block;
		device.length = (size_t)strtoul(word, NULL, 10);
		while ((word = strtok(NULL, " \n")) != NULL) {
			unsigned gpio, alternate, value = ERX_PIN_PULL_KEEP;

			if (strcmp(word, "pull") == 0)
				pulls = true;
			else if (strchr(word, ':') == NULL && pulls && pull < ERX_BCM2711_PINS_PULL_REGISTERS)
				block[PULL_WORD + pull++] = (uint32_t)strtoul(word, NULL, 16);
			else if (strchr(word, ':') == NULL && !pulls && fsel < ERX_BCM2711_PINS_FSEL_REGISTERS)
				block[fsel++] = (uint32_t)strtoul(word, NULL, 16);
			else if (count < sizeof(rows) / sizeof(rows[0]) && sscanf(word, "%u:%u:%u", &gpio, &alternate, &value) >= 2)
				rows[count++] = (erx_mf_pin_t){ .pin = gpio, .function = ERX_PIN_FUNCTION_ALTERNATE,
				    .alternate = alternate, .pull = value };
		}
		fputs(outcome_name(erx_fiasco_bcm2711_pins_apply(device, rows, count)), stdout);
		for (uint32_t at = 0; at < ERX_BCM2711_PINS_FSEL_REGISTERS; at++)
			printf(" %08" PRIx32, block[at]);
		if (pulls) {
			printf(" pull");
			for (uint32_t at = 0; at < ERX_BCM2711_PINS_PULL_REGISTERS; at++)
				printf(" %08" PRIx32, block[PULL_WORD + at]);
		}
		printf("\n");
	}
	return (0);
}
