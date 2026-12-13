# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'open3'
require_relative 'chokepoints_helper'

# The fiasco-charge chokepoint (docs/design-fiasco.md, "The chokepoint"): only
# charge.c makes a Fiasco call that charges a task's quota.
class ChokepointsChargeTest < Minitest::Test
  include ChokepointsHelper

  CHARGE = ['fiasco-charge'].freeze

  # The release case's seeded violation: each charging call written in the
  # service fails the check, alone.
  def test_each_charging_call_in_the_service_fails
    ['l4_task_map(t, L4_BASE_TASK_CAP, p, c)', 'l4_factory_create_irq(L4_BASE_FACTORY_CAP, c)',
     'l4_task_add_ku_mem(L4_BASE_TASK_CAP, &a)', 'l4sigma0_map_iomem(L4_BASE_PAGER_CAP, b, w, s, 0)'].each do |call|
      enforce_seeded(CHARGE, 'liberx/backend/fiasco/service.c', "int f(void) { return l4_error(#{call}); }\n")
    end
  end

  # charge.c itself makes every form, and a call that takes no kernel memory
  # (an unmap, a delete) stays wherever its undo needs it.
  def test_charge_c_and_the_freeing_calls_pass
    assert_empty evaluate([rule('fiasco-charge')], {
      'liberx/backend/fiasco/charge.c' => "void f(void) { l4_task_map(t, s, p, c); l4_factory_create(f, L4_PROTO_SEMAPHORE, c);\n" \
                                          "l4_factory_create_gate(f, c, t, l); l4_task_add_ku_mem(t, &a);\n" \
                                          "l4sigma0_map_iomem(L4_BASE_PAGER_CAP, b, w, s, 0); }\n",
      'liberx/backend/fiasco/vm.c' => "void f(void) { l4_task_unmap(t, p, L4_FP_ALL_SPACES); l4_task_delete_obj(t, c); }\n"
    })
  end

  # The UTCB probe makes its add in charge.c, so the stubs make none; the native task
  # program carries a map item with the one name it needs, and no other.
  def test_the_probes_pass_with_their_names_alone
    enforce_seeded(CHARGE, 'liberx/backend/fiasco/service_stubs.c',
                   "int64_t f(void) { return l4_error(l4_task_add_ku_mem(L4_BASE_TASK_CAP, &a)); }\n")
    assert_empty evaluate([rule('fiasco-charge')], {
      'test/guest/native_task/program.c' => "void f(l4_msg_regs_t *m) { m->mr[0] = l4_map_obj_control(0, L4_MAP_ITEM_MAP); }\n"
    })
    enforce_seeded(CHARGE, 'test/guest/native_task/program.c', "int f(void) { return l4_error(l4_task_map(t, s, p, c)); }\n")
  end

  # The range table's raise rests on no task holding a task capability
  # (docs/design-fiasco.md, "The range table"): a placement names one of its
  # kinds, never a capability. The attempt to place a raw one does not build,
  # where the kinds do; a gate is named by a gate's own pair type, so a
  # domain's own task capability, or a thread's or task's pool pair, placed
  # as a gate (the release case "no task capability") does not build either.
  def test_a_placement_names_a_kind_never_a_capability
    kinds = 'erx_fiasco_charge_place_pager(1) | erx_fiasco_charge_place_semaphore(1, 0) | ' \
            'erx_fiasco_charge_place_lock(1, 0) | erx_fiasco_charge_place_irq(1, 0, 0) | ' \
            'erx_fiasco_charge_place_gate(1, (erx_fiasco_gate_pair_t){ { 1 } }, 1)'
    assert_builds(kinds)
    refute_builds('erx_fiasco_charge_place_gate(1, erx_fiasco_task_cap(1), 1)')
    refute_builds('erx_fiasco_charge_place_gate(1, (erx_slot_pair_t){ 1 }, 1)')
    refute_builds('erx_fiasco_charge_place(erx_fiasco_task_cap(2), erx_fiasco_task_cap(1), 0, 0)')
    refute_builds('erx_fiasco_charge_map(erx_fiasco_task_cap(2), (l4_fpage_t){ 0 }, 0, 0)')
  end

  private

  def placement_build(call)
    Dir.mktmpdir do |directory|
      FileUtils.mkdir_p(File.join(directory, 'l4/sys'))
      File.write(File.join(directory, 'l4/sys/types.h'), "typedef struct { unsigned long raw; } l4_fpage_t;\n")
      File.write(File.join(directory, 'caller.c'),
                 "#include \"liberx/backend/fiasco/charge.h\"\n#include <stdint.h>\n" \
                 "uint64_t erx_fiasco_task_cap(uint32_t);\nint f(void) { return #{call}; }\n")
      Open3.capture2e(ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-Wall', '-Werror', '-fsyntax-only',
                      '-I', directory, '-I', File.join(ROOT, 'include'), '-I', ROOT, File.join(directory, 'caller.c'))
    end
  end

  def assert_builds(call)
    log, status = placement_build(call)
    assert status.success?, log
  end

  def refute_builds(call)
    log, status = placement_build(call)
    refute status.success?, "a raw placement built: #{log}"
  end
end
