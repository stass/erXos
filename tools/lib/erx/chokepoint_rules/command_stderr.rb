# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    # A command's diagnostics are its one way to standard error, and each
    # line passes the line escape (design-shell.md, "Pipelines", "Names a source chose"):
    # erx_cmd exports diagnostic/2 and report/3 and no raw write, so a
    # command reaches the stream raw only by naming it, as the context's
    # stderr key or the runtime's standard_error, or by writing to its group
    # leader, which forwards to the terminal (io's writes without a device,
    # erlang:display/1, the user device). Each is refused in a command
    # module, read with strings blanked, since a doc string may name them.
    # A command module is named *cmd_*.erl, as erx_desk_cmd_clock is.
    declare_group(
      rules: [
        Chokepoints::ErlangForbidden.new(
          name: 'command-stderr',
          rule: 'a command writes to standard error only through erx_cmd:diagnostic/2 and report/3',
          design: 'docs/design-shell.md#pipelines',
          scope: %w[erlang/apps/**/*cmd_*.erl], strings: :blanked,
          pattern: /\b(?:stderr|standard_error|user)\b|\bio\s*:\s*(?:format|fwrite|put_chars|write|nl|request)\b|\berlang\s*:\s*display\b/,
          seed: { 'erlang/apps/erx_shell/src/erx_cmd_seeded.erl' =>
                    "run(_Args, \#{stderr := {tty, Write}}) -> Write(<<27>>).\n",
                  'erlang/apps/erx_bt/src/erx_cmd_seeded.erl' =>
                    "run(_Args, _Ctx) -> io:put_chars(standard_error, <<27>>).\n",
                  'erlang/apps/erx_desk/src/erx_desk_cmd_seeded.erl' =>
                    "run([Name], _Ctx) -> io:format(\"~ts~n\", [Name]).\n",
                  'erlang/apps/erx_shell/src/erx_cmd_shown.erl' =>
                    "run([Name], _Ctx) -> erlang:display(Name).\n" }
        )
      ]
    )
  end
end
