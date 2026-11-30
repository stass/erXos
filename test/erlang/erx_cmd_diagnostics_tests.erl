%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_diagnostics_tests).
-moduledoc """
EUnit cases of the shell's diagnostics (docs/design-shell.md, "Names a
source chose"): every line a command or the shell writes to standard
error passes the line escape, so a name a file server or a peer chose,
holding ESC, a C1 control or a bidirectional override, reaches the
terminal as `<U+NNNN>` tokens and never as the control itself. The lines
run through the runner over a scratch directory, with this module as a
command, `diag_fail`, whose error reason is the term its arguments say.
odd/0 and assert_escaped/2 serve erx_cmd_mount_tests as well.
""".

-behaviour(erx_cmd).

-erx_command(diag_fail).
-erx_usage("diag_fail binary|term NAME").

-export([run/2, odd/0, assert_escaped/2]).

-include_lib("eunit/include/eunit.hrl").

-doc false.
run([<<"binary">>, Name], _Ctx) -> {error, Name};
run([<<"term">>, Name], _Ctx) -> {error, {odd, binary_to_atom(Name)}};
run(_Args, _Ctx) -> {error, usage}.

-doc """
A name holding ESC and a CSI sequence, the C1 control CSI (U+009B), the
right-to-left override (U+202E) and a backslash, which the line escape
keeps as it is.
""".
odd() -> <<"x", 27, "[2J", 16#c2, 16#9b, "y", 16#e2, 16#80, 16#ae, "z\\w">>.

-doc """
Asserts that `Err` holds `Line` and that none of odd/0's controls reaches
it raw.
""".
assert_escaped(Line, Err) ->
    ?assertMatch({_, _}, binary:match(Err, Line), Err),
    ?assertEqual(nomatch, binary:match(Err, [<<27>>, <<16#c2, 16#9b>>, <<16#e2, 16#80, 16#ae>>]), Err).

escaped() -> erx_text:escape_line(odd()).

%%% Cases

ls_reports_a_missing_name_escaped_test() ->
    with_dir(fun(Dir) ->
                     {_, <<>>, Err} = run_line([<<"ls '">>, odd(), $'], Dir),
                     assert_escaped(<<"ls: ", (escaped())/binary, ": no such file or directory\n">>, Err)
             end).

grep_reports_a_missing_file_escaped_test() ->
    with_dir(fun(Dir) ->
                     {_, <<>>, Err} = run_line([<<"grep x '">>, odd(), $'], Dir),
                     assert_escaped(<<"grep: ", (escaped())/binary, ": no such file or directory\n">>, Err)
             end).

sort_reports_a_missing_file_escaped_test() ->
    with_dir(fun(Dir) ->
                     {_, <<>>, Err} = run_line([<<"sort '">>, odd(), $'], Dir),
                     assert_escaped(<<"sort: ", (escaped())/binary, ": no such file or directory\n">>, Err)
             end).

ps_reports_an_unknown_keyword_escaped_test() ->
    with_dir(fun(Dir) ->
                     {_, _, Err} = run_line([<<"ps -o '">>, odd(), $'], Dir),
                     assert_escaped(<<"ps: ", (escaped())/binary, ": keyword not found\n">>, Err)
             end).

%% A command's binary reason, as format_error/1 passes it, and a term's,
%% whose ~tp writes an atom's U+202E as itself, are escaped where the shell
%% prints `name: reason`.
an_error_reason_is_escaped_test() ->
    with_dir(fun(Dir) ->
                     {_, <<>>, Binary} = run_line([<<"diag_fail binary '">>, odd(), $'], Dir),
                     assert_escaped(<<"diag_fail: ", (escaped())/binary, "\n">>, Binary),
                     {_, <<>>, Term} = run_line(<<"diag_fail term a", 16#e2, 16#80, 16#ae, "b">>, Dir),
                     assert_escaped(<<"diag_fail: {odd,'a<U+202E>b'}\n">>, Term)
             end).

%% A name no command or program answers to is reported escaped too.
an_unknown_name_is_escaped_test() ->
    with_dir(fun(Dir) ->
                     {_, <<>>, Err} = run_line([$', odd(), $'], Dir),
                     assert_escaped(escaped(), Err)
             end).

%%% Lines

run_line(Source, Dir) ->
    {Table, []} = erx_shell_namespace:build(
                    [{Module, Module:module_info(attributes), Module:module_info(exports)}
                     || Module <- [erx_cmd_ls, erx_cmd_grep, erx_cmd_sort, erx_cmd_ps, ?MODULE]]),
    State = erx_shell_runner:state(#{cwd => Dir, fds => #{0 => null, 1 => sink(out), 2 => sink(err)},
                                     table => Table, facets => fun() -> #{} end}),
    Shell = erx_shell_eval:new(#{}, erx_shell_runner:runner(), State),
    {ok, Done} = erx_shell_eval:run_source(iolist_to_binary(Source), Shell),
    {erx_shell_eval:status(Done), shown(out), shown(err)}.

sink(Stream) ->
    Me = self(),
    {tty, fun(Bytes) -> Me ! {Stream, iolist_to_binary(Bytes)}, ok end}.

shown(Stream) -> shown(Stream, []).

shown(Stream, Acc) ->
    receive {Stream, Bytes} -> shown(Stream, [Acc, Bytes])
    after 0 -> iolist_to_binary(Acc)
    end.

with_dir(Test) ->
    Dir = erx_test_dir:new(),
    try Test(list_to_binary(Dir))
    after file:del_dir_r(Dir)
    end.
