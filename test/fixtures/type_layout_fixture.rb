# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../../tools/lib/erx/fiasco_toolchain'

# The image of test/fixtures/type_layout_a.cpp and type_layout_b.cpp that
# test/host/type_layout_test.rb and debug_print_test.rb read layouts from.
module TypeLayoutFixture
  FIXTURES = __dir__

  # The two units, compiled where they lie so each unit is named by its file,
  # linked into one image at path, its text from 0x1000, as a kernel's
  # starts away from zero, so no null pointer falls in a function.
  def self.build(path)
    toolchain = Erx::FiascoToolchain.from_environment
    objects = %w[a b].map do |unit|
      object = File.join(File.dirname(path), "#{unit}.o")
      system(toolchain.compiler, '--target=aarch64-none-elf', '-g', '-O1', '-c', "type_layout_#{unit}.cpp", '-o', object,
             chdir: FIXTURES, exception: true)
      object
    end
    system(toolchain.linker, '--image-base=0', '-Ttext=0x1000', '-e', 'layout_probe', *objects, '-o', path, exception: true)
    toolchain
  end
end
