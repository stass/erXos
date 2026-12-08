# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Preloaded with `ruby -r` by the Makefile targets that run a test file directly: puts
# ERX_CLANG and ERX_LLD into the environment as tools/erx does at entry, so the test reads
# them whether or not the caller exported them.
require_relative 'host_toolchain'

Erx::HostToolchain.export(root: File.expand_path('../../..', __dir__))
