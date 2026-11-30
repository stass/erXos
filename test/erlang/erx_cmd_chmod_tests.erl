%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_chmod_tests).
-moduledoc """
EUnit cases of the shell's `chmod` (docs/design-shell.md, "Text
commands"): the modes it computes, octal and symbolic, against FreeBSD
15.1's setmode(3) (lib/libc/gen/setmode.c) and the examples of its
chmod(1), and whole lines run by the runner over a scratch directory:
the modes it sets, `-R`, a mode that starts with `-`, and its
diagnostics and statuses.
""".

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

%%% Modes

%% Mode, the old permission bits, whether the file is a directory, and
%% the new bits, under the umask 022 a session applies. The comments
%% name the clause of setmode.c each case turns on.
modes_test_() ->
    [?_assertEqual({Spec, Old, New}, {Spec, Old, new_mode(Spec, Old, Dir)})
     || {Spec, Old, Dir, New} <-
            [{<<"644">>, 8#4755, false, 8#644},              % absolute: every bit replaced
             {<<"0">>, 8#777, false, 0},
             {<<"7777">>, 0, false, 8#7777},
             {<<"u+x">>, 8#644, false, 8#744},
             {<<"go-w">>, 8#666, false, 8#644},              % chmod(1)'s example
             {<<"a=rx">>, 8#777, false, 8#555},
             {<<"=rw,+X">>, 8#744, false, 8#755},            % chmod(1): keeps an x it has
             {<<"=rw,+X">>, 8#644, false, 8#644},
             {<<"+X">>, 8#700, true, 8#711},                 % X: a directory gets x
             {<<"u=rwx,go=u-w">>, 0, false, 8#755},          % chmod(1)'s example
             {<<"g=u-w">>, 8#640, false, 8#640},
             {<<"go=">>, 8#777, false, 8#700},
             {<<"o=g">>, 8#750, false, 8#755},               % copy another class's bits
             {<<"+w">>, 8#444, false, 8#644},                % no who: the umask's clear bits
             {<<"-w">>, 8#666, false, 8#466},                % addcmd(): (who ? who : mask) & perm
             {<<"u+s">>, 8#755, false, 8#4755},
             {<<"o+s">>, 8#755, false, 8#755},               % only "other": set-id ignored
             {<<"o+t">>, 8#755, false, 8#755},
             {<<"+t">>, 8#755, true, 8#1755},
             {<<"u+r,g+w">>, 0, false, 8#420},
             {<<"u+w-r">>, 8#400, false, 8#200},             % a second op of the same who
             {<<"a-X">>, 8#600, true, 8#711}]].              % X sets whatever the op

new_mode(Spec, Old, Dir) ->
    {ok, Mode} = erx_cmd_chmod:compile(Spec, 8#022),
    erx_cmd_chmod:apply_mode(Mode, Old, Dir).

%% Modes setmode(3) refuses: a non-octal digit or a bit past 07777, an
%% empty mode, a clause without an operator, an unknown permission, and
%% an empty clause after a comma.
invalid_modes_test_() ->
    [?_assertEqual({Spec, error}, {Spec, erx_cmd_chmod:compile(Spec, 8#022)})
     || Spec <- [<<"8">>, <<"644x">>, <<"17777">>, <<>>, <<"u">>, <<"u+q">>, <<"x+">>,
                 <<"a+rw,">>]].

%%% Lines

run_line(Source, Dir) ->
    {Table, []} = erx_shell_namespace:build(
                    [{Module, Module:module_info(attributes), Module:module_info(exports)}
                     || Module <- [erx_cmd_chmod]]),
    State = erx_shell_runner:state(#{cwd => Dir, fds => #{0 => null, 1 => sink(out), 2 => sink(err)},
                                     table => Table, facets => fun() -> #{} end}),
    Shell = erx_shell_eval:new(#{}, erx_shell_runner:runner(), State),
    {ok, Done} = erx_shell_eval:run_source(Source, Shell),
    {erx_shell_eval:status(Done), shown(out), shown(err)}.

sink(Stream) ->
    Me = self(),
    {tty, fun(Bytes) -> Me ! {Stream, iolist_to_binary(Bytes)}, ok end}.

shown(Stream) -> shown(Stream, []).

shown(Stream, Acc) ->
    receive {Stream, Bytes} -> shown(Stream, [Acc, Bytes])
    after 0 -> iolist_to_binary(Acc)
    end.

with_tree(Test) ->
    Dir = erx_test_dir:new(),
    try
        ok = file:make_dir(filename:join(Dir, "d")),
        ok = file:make_dir(filename:join(Dir, "d/e")),
        [ok = file:write_file(filename:join(Dir, Name), <<>>) || Name <- ["f", "d/g", "d/e/h"]],
        [ok = file:change_mode(filename:join(Dir, Name), 8#644) || Name <- ["f", "d/g", "d/e/h"]],
        Test(list_to_binary(Dir))
    after
        [file:change_mode(filename:join(Dir, Name), 8#755) || Name <- ["d", "d/e"]],
        file:del_dir_r(Dir)
    end.

mode_of(Dir, Name) ->
    {ok, #file_info{mode = Mode}} = file:read_file_info(filename:join(Dir, Name)),
    Mode band 8#7777.

chmod_sets_modes_test() ->
    with_tree(fun(Dir) ->
                      ?assertEqual({<<>>, <<>>, <<>>}, run_line(<<"chmod 600 f">>, Dir)),
                      ?assertEqual(8#600, mode_of(Dir, "f")),
                      ?assertEqual({<<>>, <<>>, <<>>}, run_line(<<"chmod g+r,o=g f">>, Dir)),
                      ?assertEqual(8#644, mode_of(Dir, "f")),
                      %% A mode that starts with `-` is the mode, as FreeBSD's
                      %% option loop hands `-w` back (bin/chmod/chmod.c).
                      ?assertEqual({<<>>, <<>>, <<>>}, run_line(<<"chmod -w f">>, Dir)),
                      ?assertEqual(8#444, mode_of(Dir, "f")),
                      %% Without -R a directory's names keep their modes.
                      ?assertEqual({<<>>, <<>>, <<>>}, run_line(<<"chmod 700 d">>, Dir)),
                      ?assertEqual({8#700, 8#644}, {mode_of(Dir, "d"), mode_of(Dir, "d/g")})
              end).

%% -R changes a directory before it reads it, as FreeBSD changes it at
%% FTS_D, so a mode that makes a directory readable reaches what it holds.
chmod_recursive_test() ->
    with_tree(fun(Dir) ->
                      ?assertEqual({<<>>, <<>>, <<>>}, run_line(<<"chmod -R go-rwx d">>, Dir)),
                      ?assertEqual([8#700, 8#600, 8#700, 8#600, 8#644],
                                   [mode_of(Dir, Name) || Name <- ["d", "d/g", "d/e", "d/e/h", "f"]]),
                      %% A directory it cannot read is reported after its mode changed.
                      ?assertEqual({<<"1">>, <<>>, <<"chmod: d: permission denied\n">>},
                                   run_line(<<"chmod -R 0 d">>, Dir)),
                      ?assertEqual({<<>>, <<>>, <<>>}, run_line(<<"chmod -R 755 d">>, Dir)),
                      ?assertEqual([8#755, 8#755, 8#755, 8#755],
                                   [mode_of(Dir, Name) || Name <- ["d", "d/g", "d/e", "d/e/h"]])
              end).

%% A diagnostic's subject passes the line escape (erx_cmd:report/3): a name
%% holding ESC and a C1 control (CSI, U+009B) reaches the terminal escaped.
chmod_escapes_the_names_it_reports_test() ->
    Odd = <<"x", 27, "[2J", 16#c2, 16#9b, "y">>,
    with_tree(fun(Dir) ->
                      {<<"1">>, <<>>, Err} = run_line(<<"chmod 600 '", Odd/binary, "'">>, Dir),
                      ?assertEqual(<<"chmod: ", (erx_text:escape_line(Odd))/binary,
                                     ": no such file or directory\n">>, Err),
                      ?assertEqual(nomatch, binary:match(Err, [<<27>>, <<16#c2, 16#9b>>]))
              end).

chmod_diagnostics_test() ->
    with_tree(fun(Dir) ->
                      ?assertEqual({<<"1">>, <<>>, <<"chmod: invalid file mode: 9\n">>},
                                   run_line(<<"chmod 9 f">>, Dir)),
                      ?assertEqual(8#644, mode_of(Dir, "f")),
                      ?assertEqual({<<"1">>, <<>>, <<"chmod: missing: no such file or directory\n">>},
                                   run_line(<<"chmod 600 missing f">>, Dir)),
                      ?assertEqual(8#600, mode_of(Dir, "f")),
                      Usage = <<"usage: chmod [-R] mode file ...\n">>,
                      ?assertEqual({<<"usage">>, <<>>, Usage}, run_line(<<"chmod 600">>, Dir)),
                      ?assertEqual({<<"usage">>, <<>>, Usage}, run_line(<<"chmod -h 600 f">>, Dir))
              end).
