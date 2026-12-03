# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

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
     'l4_task_add_ku_mem(L4_BASE_TASK_CAP, &a)'].each do |call|
      enforce_seeded(CHARGE, 'liberx/backend/fiasco/service.c', "int f(void) { return l4_error(#{call}); }\n")
    end
  end

  # charge.c itself makes every form, and a call that takes no kernel memory
  # (an unmap, a delete) stays wherever its undo needs it.
  def test_charge_c_and_the_freeing_calls_pass
    assert_empty evaluate([rule('fiasco-charge')], {
      'liberx/backend/fiasco/charge.c' => "void f(void) { l4_task_map(t, s, p, c); l4_factory_create(f, L4_PROTO_SEMAPHORE, c);\n" \
                                          "l4_factory_create_gate(f, c, t, l); l4_task_add_ku_mem(t, &a); }\n",
      'liberx/backend/fiasco/vm.c' => "void f(void) { l4_task_unmap(t, p, L4_FP_ALL_SPACES); l4_task_delete_obj(t, c); }\n"
    })
  end

  # The probes read Fiasco's own answer with the one name each needs, and no other.
  def test_the_probes_pass_with_their_names_alone
    assert_empty evaluate([rule('fiasco-charge')], {
      'liberx/backend/fiasco/service_stubs.c' => "int64_t f(void) { return l4_error(l4_task_add_ku_mem(L4_BASE_TASK_CAP, &a)); }\n",
      'test/guest/native_task/program.c' => "void f(l4_msg_regs_t *m) { m->mr[0] = l4_map_obj_control(0, L4_MAP_ITEM_MAP); }\n"
    })
    enforce_seeded(CHARGE, 'test/guest/native_task/program.c', "int f(void) { return l4_error(l4_task_map(t, s, p, c)); }\n")
  end
end
