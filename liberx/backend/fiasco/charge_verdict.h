/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_CHARGE_VERDICT_H
#define ERX_FIASCO_CHARGE_VERDICT_H

#include <stdint.h>

/*
 * What Fiasco's answer to a step that charges a quota means. Only the one status
 * Fiasco gives when the quota has no memory for the step is a refusal the caller
 * undoes and answers ERX_ENOMEM; any other error is the root's defect (a stale
 * capability, a missing right, a malformed flexpage), which ends the machine.
 */
typedef enum erx_fiasco_charge_verdict {
	ERX_FIASCO_CHARGE_TAKEN,
	ERX_FIASCO_CHARGE_REFUSED,
	ERX_FIASCO_CHARGE_UNHELD,
	ERX_FIASCO_CHARGE_DEFECT
} erx_fiasco_charge_verdict_t;

/* status is l4_error's answer, refusal the status that means no memory for this step. */
erx_fiasco_charge_verdict_t erx_fiasco_charge_verdict(int64_t status, int64_t refusal);

/*
 * sigma0's I/O-memory map into the root (docs/design-fiasco.md, "The construction"). Its
 * library sends one IPC per chunk and answers 0 once every chunk is mapped, or stops at the
 * first failing chunk, keeping the chunks before it mapped, and answers
 * ERX_FIASCO_SIGMA0_IPC_FAILED for any IPC error, -1 for a misaligned request and
 * ERX_FIASCO_SIGMA0_UNHELD for sigma0's own refusal of a range no one region of its I/O
 * memory holds, RAM among them. The root's quota refusing a chunk's page table or mapping node is an
 * IPC error: the kernel's Map_failed (16) in the receive phase (bit 0), which the library read
 * from the calling thread's error word, masked to its low five bits, and which stays
 * there after it answers (fiasco/kernel/src/abi/l4_error.cpp; kern/thread-ipc.cpp).
 */
#define ERX_FIASCO_SIGMA0_IPC_FAILED		(-2)
#define ERX_FIASCO_SIGMA0_UNHELD		(-3)
#define ERX_FIASCO_IPC_RECEIVE_MAP_FAILED	0x11u

/*
 * library is l4sigma0_map_iomem's answer and error the calling thread's error word after it,
 * masked. Only the quota's refusal, an IPC failure whose error is the receive's map failure,
 * is ERX_FIASCO_CHARGE_REFUSED, and sigma0's refusal of a range it does not hold is
 * ERX_FIASCO_CHARGE_UNHELD; error counts only after an IPC failure, since any other answer
 * leaves in the word whatever an earlier IPC wrote.
 */
erx_fiasco_charge_verdict_t erx_fiasco_charge_iomem_verdict(int64_t library, uint64_t error);

#endif /* ERX_FIASCO_CHARGE_VERDICT_H */
