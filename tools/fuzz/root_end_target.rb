# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The decoding of the root's request for a reset after its record (tools/fuzz/root_end_fuzz.c):
# the word count, the cause and the record's address. Seeds: the root's halt, fault and missed
# pet, the kernel's own cause, a request of two words, a misaligned record and one past the
# address space.
def root_end_input(words: 4, cause: 2, record: 0x40_0000)
  [words, cause, record].pack('L<Q<Q<')
end

Erx::PackFuzz.declare_target(
  sources: ['kernel/core/machine_stop.c'],
  includes: [*Erx::PackFuzz::INCLUDES, '.'],
  seeds: {
    'halt' => root_end_input,
    'fault' => root_end_input(cause: 1),
    'watchdog' => root_end_input(cause: 3),
    'panic' => root_end_input(cause: 4),
    'two-words' => root_end_input(words: 2),
    'misaligned' => root_end_input(record: 0x40_0004),
    'past-space' => root_end_input(record: (1 << 64) - 8)
  }
)
