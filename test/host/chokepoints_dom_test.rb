# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'chokepoints_helper'

class ChokepointsDomTest < Minitest::Test
  include ChokepointsHelper

  CONFIGURED_CALL = "status = erx_dom_plan_configured(&lib->view, id, row, &plan);\n"

  # Manifest startup (dom_boot.c) is the one caller of the configured entry on
  # the target: the apply phase, which applies every plan, and the NIF, which a
  # domain facet reaches, are refused, as is a call of the partial entry from
  # manifest startup, which has no caller yet.
  def test_only_manifest_startup_calls_the_configured_entry
    entries = [rule('dom-manifest-entries'), rule('dom-partial-entry-uncalled')]
    assert_empty evaluate(entries, { Rules::DOM_BOOT => CONFIGURED_CALL,
                                     Rules::DOM_HOST_PLANNER => CONFIGURED_CALL,
                                     Rules::DOM_APPLY => "/* not erx_dom_plan_configured */\nx;\n" })
    found = evaluate(entries, { Rules::DOM_APPLY => "x;\n#{CONFIGURED_CALL}" })
    assert_equal ['dom-manifest-entries: liberx/system/dom_apply.c:2'], found.map { |v| "#{v.rule}: #{v.path}:#{v.line}" }
    # The NIF's configured entry is allowed; the lifecycle code, which a
    # domain facet's requests reach, may name neither entry.
    assert_empty evaluate(entries, { Rules::DOM_NIF => "status = erx_dom_lib_configured(lib, id, row, &created);\n" })
    refute_empty evaluate(entries, { Rules::DOM_LIFE => CONFIGURED_CALL })
    refute_empty evaluate(entries, { Rules::DOM_LIFE => "status = erx_dom_lib_configured(lib, id, row, &created);\n" })
    assert_empty evaluate(entries, { Rules::DOM_LIB_HEADER => "erx_status_t erx_dom_lib_configured(void);\n" })
    # A session's entries are the domain service's and the boot file's alone.
    sessions = [rule('dom-session-entries')]
    assert_empty evaluate(sessions, { Rules::DOM_NIF => "erx_dom_lib_session(lib, id, t, n, l, p, &c);\n" })
    refute_empty evaluate(sessions, { Rules::DOM_LIFE => "erx_dom_lib_session(lib, id, t, n, l, p, &c);\n" })
    assert_empty evaluate(sessions, { Rules::DOM_NIF => "erx_dom_lib_app_session(lib, id, e, m, n, l, d, k, p, &c);\n" })
    refute_empty evaluate(sessions, { Rules::DOM_LIFE => "erx_dom_lib_app_session(lib, id, e, m, n, l, d, k, p, &c);\n" })
    refute_empty evaluate(sessions, { Rules::DOM_APPLY => "erx_dom_plan_session(v, id, t, n, l, p, &plan);\n" })
    refute_empty evaluate(sessions, { Rules::DOM_APPLY => "erx_dom_plan_app_session(v, id, e, m, n, l, p, &plan);\n" })
    found = evaluate(entries, { Rules::DOM_BOOT => "status = erx_dom_plan_partial(&lib->view, id, row, &plan);\n" })
    assert_equal ['dom-partial-entry-uncalled'], found.map(&:rule)
  end

  # The device clocks are asked only as the root's view is built (dom_boot.c), through the
  # library's private header: the root's start, which could resend a clock row after the
  # library is live, and the NIF are refused.
  def test_only_the_view_build_asks_the_device_clocks
    private = [rule('dom-apply-private')]
    call = "erx_dom_boot_clocks(lib, tables->devices);\n"
    assert_empty evaluate(private, { Rules::DOM_BOOT => call, Rules::DOM_APPLY_HEADER => "void erx_dom_boot_clocks(void);\n" })
    found = evaluate(private, { 'liberx/backend/fiasco/runtime_entry.c' => "x;\n#{call}" })
    assert_equal ['dom-apply-private: liberx/backend/fiasco/runtime_entry.c:2'], found.map { |v| "#{v.rule}: #{v.path}:#{v.line}" }
    refute_empty evaluate(private, { Rules::DOM_NIF => call })
    # The view build itself, which carries the step, is the root's start's alone.
    build = [rule('dom-boot-view-root')]
    view = "reason = erx_dom_boot_view(&library, manifest, pack, &library_tables);\n"
    assert_empty evaluate(build, { 'liberx/backend/fiasco/runtime_entry.c' => view })
    refute_empty evaluate(build, { Rules::DOM_NIF => view })
    refute_empty evaluate(build, { Rules::DOM_APPLY => view })
  end

  # An effective grant's bytes are its header's, so no file writes a declared grant into one.
  def test_only_the_grant_header_names_the_effective_bytes
    opaque = [rule('grant-effective-opaque')]
    assert_empty evaluate(opaque, { 'include/erx/grant.h' => "\tunsigned char grant_opaque[48];\n",
                                    Rules::DOM_APPLY => "grant = erx_grant_effective_read(&e); my_grant_opaque = 0;\n" })
    found = evaluate(opaque, { Rules::DOM_APPLY => "\ne.grant_opaque[0] = 1;\n" })
    assert_equal ['grant-effective-opaque: liberx/system/dom_apply.c:2'], found.map { |v| "#{v.rule}: #{v.path}:#{v.line}" }
  end
end
