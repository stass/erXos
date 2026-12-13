# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/checks'

# The seeds' anchor check (Erx::NativeSeeds, run by `make check` through Checks on
# Checks::SEED_PLANTS, the native suites' and the prim_file test's): the tree passes, and a
# seed whose from text its file holds no times, or twice, fails by name, without QEMU or
# the hosted run.
class NativeSeedAnchorsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PLANTS = Erx::Checks::SEED_PLANTS
  def tree = Erx::NativeSeeds.files(PLANTS).to_h { |path| [path, File.binread(File.join(ROOT, path))] }

  def test_the_tree_passes
    assert_empty Erx::NativeSeeds.violations(tree, plants: PLANTS)
  end

  # The seed: the client's offset rule moving away from the text the append seed replaces,
  # as the files rewrite left the prim_file test's seeds planting nothing.
  def test_a_stale_prim_file_seed_fails_by_name
    plant = Erx::PrimFileSeeds::PLANTS.fetch('prim_file append')
    files = tree
    files[plant.file] = files.fetch(plant.file).sub(plant.from, "offset_after(\#{append := true}, _, Count, At) -> checked_offset(At + Count).\n")
    assert_equal ["native seed prim_file append: #{plant.file} holds its from text 0 times, not once"],
                 Erx::NativeSeeds.violations(files, plants: PLANTS)
  end

  # The seed: a source edit that moves away from a seed's from text, as the ack's move out of
  # irq.c left 'the ack removed' planting nothing.
  def test_a_stale_seed_fails_by_name
    plant = Erx::NativeSeeds::SEEDS.fetch('a missed pet powers off').plants.first
    files = tree
    files[plant.file] = files.fetch(plant.file).sub(plant.from, 'machine_end(ERX_FIASCO_END_PET, 0);')
    assert_equal ["native seed a missed pet powers off: #{plant.file} holds its from text 0 times, not once"], Erx::NativeSeeds.violations(files)
  end

  def test_a_seed_whose_text_occurs_twice_fails
    plant = Erx::NativeSeeds::SYSFUZZ_PLANTS.fetch('neighbour')
    files = tree
    files[plant.file] = files.fetch(plant.file) + plant.from
    assert_equal ["native seed the syscall fuzz memory check catches a write in the neighbour: #{plant.file} holds its from text 2 times, not once"],
                 Erx::NativeSeeds.violations(files)
  end
end
