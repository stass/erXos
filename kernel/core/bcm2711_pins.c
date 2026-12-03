/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/core/bcm2711_pins.h"
#include "erx/hw/bcm2711_gpio.h"

#define nitems(array)	(sizeof(array) / sizeof((array)[0]))

/*
 * Each register's fields, the first register's first: a word the plan changes keeps only
 * these bits, so its reserved bits are clear and the generated write, which refuses them,
 * takes it.
 */
static const uint32_t fsel_fields[ERX_BCM2711_PINS_FSEL_REGISTERS] = {
	ERX_BCM2711_GPIO_GPFSEL0_PRESERVE, ERX_BCM2711_GPIO_GPFSEL1_PRESERVE, ERX_BCM2711_GPIO_GPFSEL2_PRESERVE,
	ERX_BCM2711_GPIO_GPFSEL3_PRESERVE, ERX_BCM2711_GPIO_GPFSEL4_PRESERVE, ERX_BCM2711_GPIO_GPFSEL5_PRESERVE,
};
static const uint32_t pull_fields[ERX_BCM2711_PINS_PULL_REGISTERS] = {
	ERX_BCM2711_GPIO_PUP_PDN0_PRESERVE, ERX_BCM2711_GPIO_PUP_PDN1_PRESERVE, ERX_BCM2711_GPIO_PUP_PDN2_PRESERVE,
	ERX_BCM2711_GPIO_PUP_PDN3_PRESERVE,
};

/*
 * Each alternate's code, by alternate number. Every FSEL field takes the SVD's one FUNCTION
 * enumeration (derivedFrom), so FSEL0's values are every field's.
 */
static const uint32_t functions[] = {
	ERX_BCM2711_GPIO_GPFSEL0_FSEL0_ALT0, ERX_BCM2711_GPIO_GPFSEL0_FSEL0_ALT1, ERX_BCM2711_GPIO_GPFSEL0_FSEL0_ALT2,
	ERX_BCM2711_GPIO_GPFSEL0_FSEL0_ALT3, ERX_BCM2711_GPIO_GPFSEL0_FSEL0_ALT4, ERX_BCM2711_GPIO_GPFSEL0_FSEL0_ALT5,
};

/*
 * Each pull's code, by the row's pin_pull value (abi/manifest.txt). Every PULL field takes
 * the SVD's one PULL enumeration, so PULL0's values are every field's. keep has no code:
 * the plan never writes its pull.
 */
static const uint32_t pulls[] = {
	[ERX_PIN_PULL_NONE] = ERX_BCM2711_GPIO_PUP_PDN0_PULL0_NONE,
	[ERX_PIN_PULL_UP] = ERX_BCM2711_GPIO_PUP_PDN0_PULL0_UP,
	[ERX_PIN_PULL_DOWN] = ERX_BCM2711_GPIO_PUP_PDN0_PULL0_DOWN,
};

/*
 * Writes code into GPIO gpio's FSEL field of *words; false for a pin outside banks 1 and 2.
 * The cases are the pins this core sets, so bank 0 is refused because it has none, and each
 * calls its field's generated setter directly: the C17 cores make no indirect call
 * (kernel/stack_targets.txt). GPFSEL2 holds GPIO 20 to 29, GPFSEL3 30 to 39, GPFSEL4 40 to
 * 49 and GPFSEL5 50 to 57.
 */
static bool
fsel_set(erx_bcm2711_pins_words_t *words, uint32_t gpio, uint32_t code)
{
	switch (gpio) {
	case 28:
		return (erx_bcm2711_gpio_gpfsel2_fsel28_set(words->fsel[2], code, &words->fsel[2]));
	case 29:
		return (erx_bcm2711_gpio_gpfsel2_fsel29_set(words->fsel[2], code, &words->fsel[2]));
	case 30:
		return (erx_bcm2711_gpio_gpfsel3_fsel30_set(words->fsel[3], code, &words->fsel[3]));
	case 31:
		return (erx_bcm2711_gpio_gpfsel3_fsel31_set(words->fsel[3], code, &words->fsel[3]));
	case 32:
		return (erx_bcm2711_gpio_gpfsel3_fsel32_set(words->fsel[3], code, &words->fsel[3]));
	case 33:
		return (erx_bcm2711_gpio_gpfsel3_fsel33_set(words->fsel[3], code, &words->fsel[3]));
	case 34:
		return (erx_bcm2711_gpio_gpfsel3_fsel34_set(words->fsel[3], code, &words->fsel[3]));
	case 35:
		return (erx_bcm2711_gpio_gpfsel3_fsel35_set(words->fsel[3], code, &words->fsel[3]));
	case 36:
		return (erx_bcm2711_gpio_gpfsel3_fsel36_set(words->fsel[3], code, &words->fsel[3]));
	case 37:
		return (erx_bcm2711_gpio_gpfsel3_fsel37_set(words->fsel[3], code, &words->fsel[3]));
	case 38:
		return (erx_bcm2711_gpio_gpfsel3_fsel38_set(words->fsel[3], code, &words->fsel[3]));
	case 39:
		return (erx_bcm2711_gpio_gpfsel3_fsel39_set(words->fsel[3], code, &words->fsel[3]));
	case 40:
		return (erx_bcm2711_gpio_gpfsel4_fsel40_set(words->fsel[4], code, &words->fsel[4]));
	case 41:
		return (erx_bcm2711_gpio_gpfsel4_fsel41_set(words->fsel[4], code, &words->fsel[4]));
	case 42:
		return (erx_bcm2711_gpio_gpfsel4_fsel42_set(words->fsel[4], code, &words->fsel[4]));
	case 43:
		return (erx_bcm2711_gpio_gpfsel4_fsel43_set(words->fsel[4], code, &words->fsel[4]));
	case 44:
		return (erx_bcm2711_gpio_gpfsel4_fsel44_set(words->fsel[4], code, &words->fsel[4]));
	case 45:
		return (erx_bcm2711_gpio_gpfsel4_fsel45_set(words->fsel[4], code, &words->fsel[4]));
	case 46:
		return (erx_bcm2711_gpio_gpfsel4_fsel46_set(words->fsel[4], code, &words->fsel[4]));
	case 47:
		return (erx_bcm2711_gpio_gpfsel4_fsel47_set(words->fsel[4], code, &words->fsel[4]));
	case 48:
		return (erx_bcm2711_gpio_gpfsel4_fsel48_set(words->fsel[4], code, &words->fsel[4]));
	case 49:
		return (erx_bcm2711_gpio_gpfsel4_fsel49_set(words->fsel[4], code, &words->fsel[4]));
	case 50:
		return (erx_bcm2711_gpio_gpfsel5_fsel50_set(words->fsel[5], code, &words->fsel[5]));
	case 51:
		return (erx_bcm2711_gpio_gpfsel5_fsel51_set(words->fsel[5], code, &words->fsel[5]));
	case 52:
		return (erx_bcm2711_gpio_gpfsel5_fsel52_set(words->fsel[5], code, &words->fsel[5]));
	case 53:
		return (erx_bcm2711_gpio_gpfsel5_fsel53_set(words->fsel[5], code, &words->fsel[5]));
	case 54:
		return (erx_bcm2711_gpio_gpfsel5_fsel54_set(words->fsel[5], code, &words->fsel[5]));
	case 55:
		return (erx_bcm2711_gpio_gpfsel5_fsel55_set(words->fsel[5], code, &words->fsel[5]));
	case 56:
		return (erx_bcm2711_gpio_gpfsel5_fsel56_set(words->fsel[5], code, &words->fsel[5]));
	case 57:
		return (erx_bcm2711_gpio_gpfsel5_fsel57_set(words->fsel[5], code, &words->fsel[5]));
	default:
		return (false);
	}
}

/*
 * Writes code into GPIO gpio's PULL field of *words; false for a pin outside banks 1 and 2,
 * as fsel_set. PUP_PDN1 holds GPIO 16 to 31, PUP_PDN2 32 to 47 and PUP_PDN3 48 to 57.
 */
static bool
pull_set(erx_bcm2711_pins_words_t *words, uint32_t gpio, uint32_t code)
{
	switch (gpio) {
	case 28:
		return (erx_bcm2711_gpio_pup_pdn1_pull28_set(words->pull[1], code, &words->pull[1]));
	case 29:
		return (erx_bcm2711_gpio_pup_pdn1_pull29_set(words->pull[1], code, &words->pull[1]));
	case 30:
		return (erx_bcm2711_gpio_pup_pdn1_pull30_set(words->pull[1], code, &words->pull[1]));
	case 31:
		return (erx_bcm2711_gpio_pup_pdn1_pull31_set(words->pull[1], code, &words->pull[1]));
	case 32:
		return (erx_bcm2711_gpio_pup_pdn2_pull32_set(words->pull[2], code, &words->pull[2]));
	case 33:
		return (erx_bcm2711_gpio_pup_pdn2_pull33_set(words->pull[2], code, &words->pull[2]));
	case 34:
		return (erx_bcm2711_gpio_pup_pdn2_pull34_set(words->pull[2], code, &words->pull[2]));
	case 35:
		return (erx_bcm2711_gpio_pup_pdn2_pull35_set(words->pull[2], code, &words->pull[2]));
	case 36:
		return (erx_bcm2711_gpio_pup_pdn2_pull36_set(words->pull[2], code, &words->pull[2]));
	case 37:
		return (erx_bcm2711_gpio_pup_pdn2_pull37_set(words->pull[2], code, &words->pull[2]));
	case 38:
		return (erx_bcm2711_gpio_pup_pdn2_pull38_set(words->pull[2], code, &words->pull[2]));
	case 39:
		return (erx_bcm2711_gpio_pup_pdn2_pull39_set(words->pull[2], code, &words->pull[2]));
	case 40:
		return (erx_bcm2711_gpio_pup_pdn2_pull40_set(words->pull[2], code, &words->pull[2]));
	case 41:
		return (erx_bcm2711_gpio_pup_pdn2_pull41_set(words->pull[2], code, &words->pull[2]));
	case 42:
		return (erx_bcm2711_gpio_pup_pdn2_pull42_set(words->pull[2], code, &words->pull[2]));
	case 43:
		return (erx_bcm2711_gpio_pup_pdn2_pull43_set(words->pull[2], code, &words->pull[2]));
	case 44:
		return (erx_bcm2711_gpio_pup_pdn2_pull44_set(words->pull[2], code, &words->pull[2]));
	case 45:
		return (erx_bcm2711_gpio_pup_pdn2_pull45_set(words->pull[2], code, &words->pull[2]));
	case 46:
		return (erx_bcm2711_gpio_pup_pdn2_pull46_set(words->pull[2], code, &words->pull[2]));
	case 47:
		return (erx_bcm2711_gpio_pup_pdn2_pull47_set(words->pull[2], code, &words->pull[2]));
	case 48:
		return (erx_bcm2711_gpio_pup_pdn3_pull48_set(words->pull[3], code, &words->pull[3]));
	case 49:
		return (erx_bcm2711_gpio_pup_pdn3_pull49_set(words->pull[3], code, &words->pull[3]));
	case 50:
		return (erx_bcm2711_gpio_pup_pdn3_pull50_set(words->pull[3], code, &words->pull[3]));
	case 51:
		return (erx_bcm2711_gpio_pup_pdn3_pull51_set(words->pull[3], code, &words->pull[3]));
	case 52:
		return (erx_bcm2711_gpio_pup_pdn3_pull52_set(words->pull[3], code, &words->pull[3]));
	case 53:
		return (erx_bcm2711_gpio_pup_pdn3_pull53_set(words->pull[3], code, &words->pull[3]));
	case 54:
		return (erx_bcm2711_gpio_pup_pdn3_pull54_set(words->pull[3], code, &words->pull[3]));
	case 55:
		return (erx_bcm2711_gpio_pup_pdn3_pull55_set(words->pull[3], code, &words->pull[3]));
	case 56:
		return (erx_bcm2711_gpio_pup_pdn3_pull56_set(words->pull[3], code, &words->pull[3]));
	case 57:
		return (erx_bcm2711_gpio_pup_pdn3_pull57_set(words->pull[3], code, &words->pull[3]));
	default:
		return (false);
	}
}

/* Keeps only its fields in each of the count words of next that differs from read. */
static void
fields_kept(uint32_t *next, const uint32_t *read, const uint32_t *fields, size_t count)
{
	for (size_t reg = 0; reg < count; reg++)
		if (next[reg] != read[reg])
			next[reg] &= fields[reg];
}

/*
 * The plan is built in a copy, so a refused row leaves *words as read. Each setter takes a
 * code of its enumeration, so a setter refuses only a pin it does not have. A word the rows
 * leave as read is not written, so it keeps whatever its reserved bits read.
 */
bool
erx_bcm2711_pins_plan(const erx_mf_pin_t *rows, size_t count, erx_bcm2711_pins_words_t *words)
{
	erx_bcm2711_pins_words_t next = *words;

	if (count > ERX_BCM2711_PINS_ROWS_MAX)
		return (false);
	for (size_t at = 0; at < count; at++) {
		const erx_mf_pin_t *const row = &rows[at];

		if (row->alternate >= nitems(functions) || row->pull >= nitems(pulls) ||
		    !fsel_set(&next, row->pin, functions[row->alternate]) ||
		    (row->pull != ERX_PIN_PULL_KEEP && !pull_set(&next, row->pin, pulls[row->pull])))
			return (false);
	}
	fields_kept(next.fsel, words->fsel, fsel_fields, ERX_BCM2711_PINS_FSEL_REGISTERS);
	fields_kept(next.pull, words->pull, pull_fields, ERX_BCM2711_PINS_PULL_REGISTERS);
	*words = next;
	return (true);
}
