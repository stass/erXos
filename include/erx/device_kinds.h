/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_DEVICE_KINDS_H
#define ERX_DEVICE_KINDS_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi_reader.h"

/*
 * The kinds of device a runtime drives, one row each: a manifest device of
 * a row's role and compatible string is a row's kind, and its record carries
 * the row's names: ROLE_WORD, the record's role, and PERIPHERAL, the
 * CMSIS-SVD peripheral the device NIF opens. Every row names both. CLOCKED
 * says whether the kind's driver divides its rates from a clock only the
 * board knows: a platform row of a clocked kind carries that clock in hertz,
 * or 0 when a clock row of the platform's firmware requests names it, whose
 * answer the root writes at boot (docs/design-board-sensors.md, "Device
 * clocks"); every other row's clock is 0, and the manifest check refuses a row that
 * disagrees (docs/design-abi.md, "Devices and partition windows"). The
 * host tools read the rows through tools/lib/erx/device_kinds.rb, which
 * refuses a row it cannot read or a name longer than a record holds
 * (ERX_BOOT_NAME_WORD_MAX, erx/boot_words.h).
 *
 * erx_device_kinds are the kinds a give drives: a device of one gets a
 * record, -erx_record given, in the system domain's boot page and in a holder
 * domain's (docs/design-fiasco.md, "Boot information"), and is driven
 * (erx_dom_entry_driven, erx/dom.h). The root's reader
 * (liberx/backend/core/boot_manifest.c) and the domain library's boot view
 * (liberx/system/dom_boot_view.c) both read this table, so a further kind
 * is one more row here. A framebuffer row has none: its record is the
 * root's framebuffer record (docs/design-device-tree.md, "Facts into
 * records"), and the row names /chosen and ERX_FRAMEBUFFER_COMPATIBLE, which
 * the manifest check proves. A PCIe function's compatible string is its identity,
 * pci and its vendor and device id in four lowercase hexadecimal digits each
 * (docs/design-pcie.md, "The catalogue and gives"): qemu-xhci's pci1b36,000d and
 * the VL805's pci1106,3483, each an xHCI controller (docs/design-usb.md), and
 * the non-transitional virtio block, network and console functions, pci1af4,1042,
 * pci1af4,1041 and pci1af4,1043 (docs/design-virtio-pci.md, "One configuration
 * per device type"); a transitional virtio function is unlisted and stays off. A
 * PCIe host bridge is a kind of role configuration, QEMU virt's ECAM bridge's and
 * the BCM2711's, whose record its holder, the PCIe domain, opens its
 * configuration window by (docs/design-pcie.md, "The bridge seam").
 */
typedef struct erx_device_kind {
	uint32_t	 role;		/* ERX_MF_DEVICE_ROLE_* */
	const char	*compatible;	/* the platform record's compatible string */
	const char	*role_word;	/* a given record's ROLE; a UART's, its record */
	const char	*peripheral;	/* its PERIPHERAL, as the CMSIS-SVD source names it */
	bool		 clocked;	/* its row carries the clock its driver divides rates from */
} erx_device_kind_t;

static const erx_device_kind_t erx_device_kinds[] = {
	{ ERX_MF_DEVICE_ROLE_BLOCK, "virtio,mmio", "block", "virtio_blk", false },
	{ ERX_MF_DEVICE_ROLE_NETWORK, "virtio,mmio", "net", "virtio_net", false },
	{ ERX_MF_DEVICE_ROLE_NETWORK, "brcm,bcm2711-genet-v5", "net", "genet", false },
	{ ERX_MF_DEVICE_ROLE_BLOCK, "brcm,bcm2711-emmc2", "block", "sdhci", false },
	{ ERX_MF_DEVICE_ROLE_SDIO, "brcm,bcm2835-sdhci", "sdio", "sdhci", true },
	{ ERX_MF_DEVICE_ROLE_GPU, "virtio,mmio", "gpu", "virtio_mmio", false },
	{ ERX_MF_DEVICE_ROLE_INPUT, "virtio,mmio", "input", "virtio_input", false },
	{ ERX_MF_DEVICE_ROLE_SERIAL, "virtio,mmio", "line", "virtio_mmio", false },
	{ ERX_MF_DEVICE_ROLE_I2C, "brcm,bcm2835-i2c", "i2c", "bsc", true },
	{ ERX_MF_DEVICE_ROLE_SPI, "brcm,bcm2835-spi", "spi", "bcm2711_spi", true },
	{ ERX_MF_DEVICE_ROLE_RTC, "arm,pl031", "rtc", "pl031", false },
	{ ERX_MF_DEVICE_ROLE_USB, "pci1b36,000d", "usb", "xhci", false },
	{ ERX_MF_DEVICE_ROLE_USB, "pci1106,3483", "usb", "xhci", false },
	{ ERX_MF_DEVICE_ROLE_BLOCK, "pci1af4,1042", "block", "virtio_pci_blk", false },
	{ ERX_MF_DEVICE_ROLE_NETWORK, "pci1af4,1041", "net", "virtio_pci_net", false },
	{ ERX_MF_DEVICE_ROLE_SERIAL, "pci1af4,1043", "line", "virtio_pci", false },
	{ ERX_MF_DEVICE_ROLE_CONFIGURATION, "pci-host-ecam-generic", "configuration", "pci_ecam", false },
	{ ERX_MF_DEVICE_ROLE_CONFIGURATION, "brcm,bcm2711-pcie", "configuration", "bcm2711_pcie", false },
};

/*
 * The UARTs a console may be (docs/design-fiasco.md, "The console"): the
 * root writes the record -erx_record ROLE_WORD PERIPHERAL ... for the UART
 * machine.console names from its row here, erx_console starts the driver of
 * that PERIPHERAL, and the manifest check refuses a console of a compatible
 * string no row names. A UART is not a kind a give drives: what record a UART
 * gets follows from whether machine.console or machine.hostlink names it, not
 * from its compatible string, so these rows are a table of their own, which
 * neither reader of erx_device_kinds reads.
 */
static const erx_device_kind_t erx_uart_kinds[] = {
	{ ERX_MF_DEVICE_ROLE_UART, "arm,pl011", "console", "pl011", true },
	{ ERX_MF_DEVICE_ROLE_UART, "brcm,bcm2835-aux-uart", "console", "mini_uart", false },
};

/*
 * The devices the root drives itself, in the platform layer's place
 * (erx_fiasco_program_board, liberx/backend/fiasco/runtime_entry.h, and the
 * random generator erx_fiasco_rng200_read reads): each through the unit of
 * its compatible string that the manifest gives the system domain
 * (erx_boot_held_row), once the device tree confirms the row. PERIPHERAL is
 * the CMSIS-SVD peripheral whose generated accessors its shim uses. The root
 * writes no record of one, so a row has no role word; the root names a row
 * by the device's erx_root_device_name_t (erx_root_device_compatible). The
 * build proves that each one's address block lies within the pages of its
 * platform row (tools/lib/erx/device_reach.rb) from these rows alone, read
 * through tools/lib/erx/device_kinds.rb, which refuses a table that is not
 * one row per name in the names' order, so a name left without a row, which
 * C would leave a NULL row, fails every platform record's load. So a device
 * the root drives through an SVD shim is one row here, and a compatible
 * string defined anywhere else is none of the root's.
 */
typedef enum erx_root_device_name {
	ERX_ROOT_DEVICE_PINS,		/* the pin controller (docs/design-header-io.md, "On-board pins") */
	ERX_ROOT_DEVICE_WATCHDOG,	/* the hardware watchdog (docs/design-platforms.md, "The watchdog") */
	ERX_ROOT_DEVICE_MAILBOX,	/* the firmware's mailbox (erx/core/vc_mailbox.h) */
	ERX_ROOT_DEVICE_RNG,		/* the random generator (docs/design-platforms.md, "Entropy sources") */
	ERX_ROOT_DEVICES_COUNT
} erx_root_device_name_t;

typedef struct erx_root_device {
	const char	*compatible;	/* its platform row's compatible string */
	const char	*peripheral;	/* the CMSIS-SVD peripheral its shim's accessors come from */
} erx_root_device_t;

static const erx_root_device_t erx_root_devices[] = {
	[ERX_ROOT_DEVICE_PINS] = { "brcm,bcm2711-gpio", "bcm2711_gpio" },
	[ERX_ROOT_DEVICE_WATCHDOG] = { "brcm,bcm2835-pm-wdt", "pm_wdt" },
	[ERX_ROOT_DEVICE_MAILBOX] = { "brcm,bcm2835-mbox", "vc_mbox" },
	[ERX_ROOT_DEVICE_RNG] = { "brcm,bcm2711-rng200", "rng200" },
};

#define ERX_FRAMEBUFFER_COMPATIBLE	"simple-framebuffer"

#define ERX_DEVICE_KINDS_COUNT	(sizeof(erx_device_kinds) / sizeof(erx_device_kinds[0]))
#define ERX_UART_KINDS_COUNT	(sizeof(erx_uart_kinds) / sizeof(erx_uart_kinds[0]))

/* The last name has a row; a name before it without one is device_kinds.rb's to refuse. */
_Static_assert(sizeof(erx_root_devices) / sizeof(erx_root_devices[0]) == ERX_ROOT_DEVICES_COUNT,
    "erx_root_devices ends at the last erx_root_device_name_t");

/* The compatible string of the root's device. */
static inline const char *
erx_root_device_compatible(erx_root_device_name_t device)
{
	return (erx_root_devices[device].compatible);
}

#endif /* ERX_DEVICE_KINDS_H */
