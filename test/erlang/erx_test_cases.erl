%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_test_cases).
-moduledoc """
A test module's cases, each run in a process of its own. EUnit runs a
module's plain cases one after another in one process, so whatever a case
leaves in that process reaches the next: a late message in its mailbox, a
link, `trap_exit`. EUnit itself leaves one: it links each case's process to
a group leader that catches the case's output and exits, `normal`, just
after the case ends, so a next case that traps exits can receive it as an
`'EXIT'` message. A plain case that runs alone ends with its process, and
nothing it leaves reaches another case; the cases a generator returns still
share the generator's one process.

A host test gives `eunit:test/2` `erx_test_cases:alone(Module)` in place of
`Module`.
""".

-export([alone/1]).

-doc """
EUnit's own tests for Module, in its order (`eunit_data:get_module_tests/2`,
which a module run uses too), each run under `{spawn, ...}`. A module with
an `eunit_wrapper_/1` is refused, since its wrapper takes the tests whole.
""".
-spec alone(module()) -> [{spawn, tuple()}].
alone(Module) ->
    Tests = eunit_data:get_module_tests(Module, []),
    true = is_list(Tests),
    [{spawn, Test} || Test <- Tests].
