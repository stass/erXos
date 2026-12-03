/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_CORE_BCM2711_PINS_H
#define ERX_CORE_BCM2711_PINS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"

/*
 * The functions and pulls of the BCM2711's on-board pins, which the root sets once at boot,
 * before any domain starts (docs/design-header-io.md, "On-board pins"): the manifest's pins
 * rows the root takes (liberx/backend/fiasco/runtime_entry.c, board_pins), each a pin, the
 * alternate number of its function and its pull, written into the four pull registers
 * GPIO_PUP_PDN_CNTRL_REG0 to REG3 and the six function-select registers GPFSEL0 to GPFSEL5.
 * This is the pure part: the new register words, from the words as read. The caller's device
 * shim reads the registers, writes the words that change, the pulls first, and reads them
 * back. The register facts are hw/svd/bcm2711_gpio/bcm2711_gpio.svd's.
 *
 * Only pins of banks 1 and 2, GPIO 28 to 57, can be set. Bank 0, GPIO 0 to 27, holds every
 * header pin, the console's and the host link's among them, whose functions config.txt
 * sets and whose plain GPIO the pin controller's driver serves at run time; no row of the
 * manifest reaches them through this core.
 */

/*
 * The device tree's compatible string of the pin controller, which the platform row names.
 * Named for its SVD peripheral, as tools/lib/erx/device_reach.rb reads it.
 */
#define ERX_BCM2711_GPIO_COMPATIBLE	"brcm,bcm2711-gpio"
/* GPFSEL0 to GPFSEL5. */
#define ERX_BCM2711_PINS_FSEL_REGISTERS	6u
/* GPIO_PUP_PDN_CNTRL_REG0 to REG3, the SVD's PUP_PDN0 to PUP_PDN3. */
#define ERX_BCM2711_PINS_PULL_REGISTERS	4u
/* The first pin of bank 1, the first this core can set. */
#define ERX_BCM2711_PINS_FIRST	28u
/* The most rows a plan takes: one for each pin of banks 1 and 2. */
#define ERX_BCM2711_PINS_ROWS_MAX	30u

/* The pin controller's words the plan reads and changes: the pulls, PUP_PDN0's first, and the functions, GPFSEL0's first. */
typedef struct erx_bcm2711_pins_words {
	uint32_t	pull[ERX_BCM2711_PINS_PULL_REGISTERS];
	uint32_t	fsel[ERX_BCM2711_PINS_FSEL_REGISTERS];
} erx_bcm2711_pins_words_t;

/*
 * Sets each of the count rows' functions in *words, the words as read, and its pull unless
 * the row's pull is keep, whose pull is never written; every other field is left as it was,
 * and a later row of one pin wins. A word the rows change keeps only its fields, so its
 * reserved bits are clear and its generated write takes it; a word they leave as read is
 * left whole. Returns false, with *words unchanged, when a row names a pin outside banks 1
 * and 2, an alternate past 5 or a pull past down, or count is past ERX_BCM2711_PINS_ROWS_MAX:
 * the plan is taken whole or not at all.
 */
bool	erx_bcm2711_pins_plan(const erx_mf_pin_t *rows, size_t count, erx_bcm2711_pins_words_t *words);

#endif /* ERX_CORE_BCM2711_PINS_H */
