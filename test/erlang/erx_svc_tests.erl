%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of an app's own tree (docs/design-app-trees.md, "A status line",
%% "Serving: `erx_svc`", "Commanding: `ctl`", Verification): erx_svc_status's format
%% and parser, erx_svc's ctl rule, and erx_svc's process with its erx_fs callbacks
%% called as a grant calls them, the test standing in for the grant that hands a ctl
%% write to the tree's process. test/host/erx_svc_test.rb runs them on stock's
%% emulator, and each seeded fault there against the case it must fail.
-module(erx_svc_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").
-include("erx_fs_waits.hrl").

-define(O_RDONLY, 0).

%% ---------------------------------------------------------------------------
%% The status format
%% ---------------------------------------------------------------------------

%% Every list of identifiers and values render/1 writes parses back to the same
%% names, with values whose unescape is the value set.
rendered_status_parses_back_test() ->
    rand:seed(exsss, {7, 7, 7}),
    lists:foreach(
      fun(_) ->
              Attributes = attributes(),
              {ok, Text} = erx_svc_status:render(Attributes),
              Lines = erx_svc_status:parse(Text),
              ?assertEqual([Name || {Name, _} <- Attributes], [Name || {Name, _} <- Lines]),
              ?assertEqual([Value || {_, Value} <- Attributes],
                           [element(2, erx_text:unescape_field(Escaped)) || {_, Escaped} <- Lines])
      end, lists:seq(1, 300)).

attributes() ->
    Names = lists:usort([identifier() || _ <- lists:seq(1, rand:uniform(6) - 1)]),
    [{Name, value_bytes(rand:uniform(24) - 1)} || Name <- Names].

identifier() ->
    First = lists:nth(rand:uniform(36), "abcdefghijklmnopqrstuvwxyz0123456789"),
    Rest = [lists:nth(rand:uniform(38), "abcdefghijklmnopqrstuvwxyz0123456789_-")
            || _ <- lists:seq(1, rand:uniform(10) - 1)],
    list_to_binary([First | Rest]).

value_bytes(N) ->
    << <<(lists:nth(rand:uniform(8), [0, 9, 10, 27, $\\, $a, 16#9B, 16#E2]))>> || _ <- lists:seq(1, N) >>.

%% Each line the format does not take is invalid, and the lines around it stand.
lines_the_format_does_not_take_are_invalid_test() ->
    Invalid = [<<"a\tx\ty\n">>,           % a raw tab inside the value
               <<"a\tx", 27, "y\n">>,     % a raw ESC
               <<"a\t\\x41\n">>,          % \x41 for A, not the escape of A
               <<"a\tx\\\n">>,            % a lone backslash
               <<"A\tx\n">>,              % a name outside the identifier form
               <<"_a\tx\n">>,
               <<"a b\tx\n">>,
               <<"\tx\n">>,
               <<"nametab\n">>],          % no tab at all
    [?assertEqual([{<<"ok">>, <<"1">>}, invalid, {<<"end">>, <<"2">>}],
                  erx_svc_status:parse(<<"ok\t1\n", Line/binary, "end\t2\n">>))
     || Line <- Invalid],
    ?assertEqual([{<<"a">>, <<"1">>}, invalid], erx_svc_status:parse(<<"a\t1\na\t2\n">>)),
    ?assertEqual([{<<"a">>, <<"1">>}, invalid], erx_svc_status:parse(<<"a\t1\nb\t2">>)),
    ?assertEqual([], erx_svc_status:parse(<<>>)),
    Long = binary:copy(<<"a">>, 64),
    ?assertEqual([invalid], erx_svc_status:parse(<<Long/binary, "\tx\n">>)).

%% Input past svc_status_max is a cut file: the lines of its first svc_status_max
%% bytes up to their last newline, then partial, wherever the cut falls.
a_cut_status_ends_partial_test() ->
    Line = <<"key\tvalue\n">>,
    Lines = binary:copy(Line, ?ERX_SVC_STATUS_MAX div byte_size(Line)),
    Filler = binary:copy(<<"x">>, ?ERX_SVC_STATUS_MAX - byte_size(Lines) - 1),
    %% A first svc_status_max bytes that end with a newline, and one byte more.
    AtNewline = <<Lines/binary, Filler/binary, "\n", "y">>,
    ?assertEqual(?ERX_SVC_STATUS_MAX + 1, byte_size(AtNewline)),
    ?assertEqual(partial, lists:last(erx_svc_status:parse(AtNewline))),
    %% A cut inside a line drops that line.
    [First | _] = Cut = erx_svc_status:parse(<<Line/binary, (binary:copy(<<"z">>, ?ERX_SVC_STATUS_MAX))/binary>>),
    ?assertEqual({<<"key">>, <<"value">>}, First),
    ?assertEqual([{<<"key">>, <<"value">>}, partial], Cut),
    ?assertEqual([partial], erx_svc_status:parse(binary:copy(<<"z">>, ?ERX_SVC_STATUS_MAX + 1))),
    ?assertNotEqual(partial, lists:last(erx_svc_status:parse(binary:part(AtNewline, 0, ?ERX_SVC_STATUS_MAX)))).

render_refuses_what_the_format_cannot_hold_test() ->
    [?assertEqual({error, badarg}, erx_svc_status:render(Attributes))
     || Attributes <- [[{<<"A">>, <<>>}], [{<<"a">>, <<>>}, {<<"a">>, <<>>}], [{<<"a">>, "x"}],
                       [{a, <<>>}], [x], nolist]],
    ?assertEqual({ok, <<"a\tx\\ty\\n\\x1B\n">>}, erx_svc_status:render([{<<"a">>, <<"x\ty\n", 27>>}])).

%% ---------------------------------------------------------------------------
%% The ctl rule
%% ---------------------------------------------------------------------------

a_ctl_write_is_one_line_at_offset_zero_test() ->
    Max = binary:copy(<<"a">>, ?ERX_SVC_CTL_MAX),
    ?assertEqual({ok, <<"boot x">>}, erx_svc:ctl_line(0, <<"boot x">>)),
    ?assertEqual({ok, <<"boot x">>}, erx_svc:ctl_line(0, <<"boot x\n">>)),
    ?assertEqual({ok, <<>>}, erx_svc:ctl_line(0, <<"\n">>)),
    ?assertEqual({ok, Max}, erx_svc:ctl_line(0, Max)),
    [?assertEqual({error, einval}, erx_svc:ctl_line(Offset, Bytes))
     || {Offset, Bytes} <- [{1, <<"boot">>}, {0, <<"a\nb">>}, {0, <<"a\n\n">>},
                            {0, <<Max/binary, "b">>}, {4096, <<"x">>}]].

handler_answers_map_to_the_write_test() ->
    ?assertEqual({ok, 5, 0}, erx_svc:result(ok, 5, 0)),
    ?assertEqual({error, ebusy}, erx_svc:result({error, ebusy}, 5, 0)),
    [?assertEqual({error, eio}, erx_svc:result(Answer, 5, 0))
     || Answer <- [okay, {ok, 1}, {error, "x"}, {error, ebusy, why}]].

%% ---------------------------------------------------------------------------
%% The tree's process
%% ---------------------------------------------------------------------------

%% A session's runtime starts the tree's process exactly when its plan serves svc
%% (docs/design-app-trees.md, "Serving: erx_svc"): kernel_safe_sup's child reads the
%% environment word serves=svc the domain service's plan writes, and starts nothing for
%% any other value or none.
serving_follows_the_plans_word_test() ->
    Key = binary_to_list(?ERX_SERVES_KEY_BYTES),
    process_flag(trap_exit, true),
    try
        [begin
             true = os:putenv(Key, Value),
             ?assertEqual(ignore, erx_svc:start_serving())
         end || Value <- ["", "none", "svcx", "files"]],
        true = os:unsetenv(Key),
        ?assertEqual(ignore, erx_svc:start_serving()),
        ?assertEqual(undefined, whereis(erx_svc)),
        true = os:putenv(Key, "svc"),
        {ok, Svc} = erx_svc:start_serving(),
        ?assertEqual(Svc, whereis(erx_svc)),
        stop(Svc),
        process_flag(trap_exit, true),
        %% After the ready report a start cannot provide svc again and fails, so
        %% kernel_safe_sup gives up and the session ends rather than serving from a
        %% process the domain service never learned of.
        persistent_term:put({erx, provides}, reported),
        ?assertMatch({error, _}, erx_svc:start_serving()),
        ?assertEqual(undefined, whereis(erx_svc))
    after
        persistent_term:erase({erx, provides}),
        os:unsetenv(Key)
    end.

tree_test_() ->
    {foreach, fun start/0, fun stop/1,
     [fun status_is_empty_until_set_and_then_reads_the_text/1,
      fun a_read_takes_the_file_as_it_is_and_no_file_passes_the_bound/1,
      fun ctl_and_files_appear_when_the_app_sets_them/1,
      fun nothing_is_written_made_removed_or_renamed_but_ctl/1,
      fun set_file_takes_one_name_other_than_status_and_ctl/1,
      fun a_ctl_write_reaches_the_handler_and_takes_its_answer/1,
      fun a_handler_that_ends_fails_its_commands_eio/1,
      fun a_read_does_not_wait_on_a_busy_handler/1]}.

start() ->
    process_flag(trap_exit, true),
    {ok, Svc} = erx_svc:start_link(),
    Svc.

stop(Svc) ->
    unlink(Svc),
    exit(Svc, kill),
    Ref = monitor(process, Svc),
    receive {'DOWN', Ref, process, Svc, _} -> ok end,
    process_flag(trap_exit, false).

fs(Svc) -> #{table => erx_svc, keeper => Svc}.

read_file(Name, Svc) ->
    Fs = fs(Svc),
    {ok, Node, _Qid} = erx_svc:walk(root, Name, Fs),
    {ok, Handle} = erx_svc:open(Node, ?O_RDONLY, Fs),
    {ok, Bytes} = erx_svc:read(Handle, 0, 65536, Fs),
    Bytes.

listing(Svc) ->
    {ok, Handle} = erx_svc:open(root, ?O_RDONLY, fs(Svc)),
    {ok, Entries} = erx_svc:readdir(Handle, 0, 100, fs(Svc)),
    [Name || {_Qid, _Offset, _Type, Name} <- Entries].

status_is_empty_until_set_and_then_reads_the_text(Svc) ->
    fun() ->
            ?assertEqual(<<>>, read_file(<<"status">>, Svc)),
            ?assertEqual(ok, erx_svc:set_status([{<<"state">>, <<"up">>}, {<<"peers">>, <<"2">>}])),
            ?assertEqual(<<"state\tup\npeers\t2\n">>, read_file(<<"status">>, Svc)),
            {ok, Node, _} = erx_svc:walk(root, <<"status">>, fs(Svc)),
            {ok, #{size := Size}} = erx_svc:getattr(Node, fs(Svc)),
            ?assertEqual(byte_size(<<"state\tup\npeers\t2\n">>), Size),
            ?assertEqual({error, badarg}, erx_svc:set_status([{<<"Bad">>, <<>>}])),
            ?assertEqual(<<"state\tup\npeers\t2\n">>, read_file(<<"status">>, Svc))
    end.

a_read_takes_the_file_as_it_is_and_no_file_passes_the_bound(Svc) ->
    fun() ->
            ok = erx_svc:set_status([{<<"n">>, <<"1">>}]),
            Fs = fs(Svc),
            {ok, Node, {_, Version1, Path}} = erx_svc:walk(root, <<"status">>, Fs),
            {ok, Handle} = erx_svc:open(Node, ?O_RDONLY, Fs),
            ?assertEqual({ok, <<"\t1\n">>}, erx_svc:read(Handle, 1, 100, Fs)),
            ok = erx_svc:set_status([{<<"n">>, <<"22">>}]),
            ?assertEqual({ok, <<"n\t22\n">>}, erx_svc:read(Handle, 0, 100, Fs)),
            ?assertEqual({ok, <<>>}, erx_svc:read(Handle, 9, 100, Fs)),
            {ok, _, {_, Version2, Path}} = erx_svc:walk(root, <<"status">>, Fs),
            ?assertNotEqual(Version1, Version2),
            Max = binary:copy(<<"x">>, ?ERX_SVC_STATUS_MAX),
            ?assertEqual(ok, erx_svc:set_file(<<"big">>, Max)),
            ?assertEqual({error, badarg}, erx_svc:set_file(<<"big">>, [Max, $y])),
            ?assertEqual(Max, read_file(<<"big">>, Svc)),
            Value = binary:copy(<<"v">>, ?ERX_SVC_STATUS_MAX),
            ?assertEqual({error, badarg}, erx_svc:set_status([{<<"n">>, Value}])),
            ?assertEqual(<<"n\t22\n">>, read_file(<<"status">>, Svc))
    end.

ctl_and_files_appear_when_the_app_sets_them(Svc) ->
    fun() ->
            ?assertEqual([<<"status">>], listing(Svc)),
            ?assertEqual({error, enoent}, erx_svc:walk(root, <<"ctl">>, fs(Svc))),
            ok = erx_svc:set_ctl(self()),
            ok = erx_svc:set_file(<<"a.console">>, [<<"boot">>, $\n]),
            ?assertEqual([<<"a.console">>, <<"ctl">>, <<"status">>], listing(Svc)),
            ?assertEqual(<<"boot\n">>, read_file(<<"a.console">>, Svc)),
            ?assertEqual(<<>>, read_file(<<"ctl">>, Svc)),
            ?assertEqual({error, enoent}, erx_svc:walk(root, <<"other">>, fs(Svc))),
            {ok, Node, _} = erx_svc:walk(root, <<"ctl">>, fs(Svc)),
            ?assertEqual({error, enotdir}, erx_svc:walk(Node, <<"x">>, fs(Svc)))
    end.

nothing_is_written_made_removed_or_renamed_but_ctl(Svc) ->
    fun() ->
            Fs = fs(Svc),
            ok = erx_svc:set_file(<<"log">>, <<"x">>),
            ok = erx_svc:set_ctl(self()),
            [?assertEqual({error, eacces}, erx_svc:open({file, Name}, Mode, Fs))
             || Name <- [<<"status">>, <<"log">>], Mode <- [?ERX_P9_O_WRONLY, ?ERX_P9_O_RDWR]],
            File = {file, 8#644, ?ERX_P9_O_WRONLY},
            ?assertEqual({error, eacces}, erx_svc:make(root, <<"new">>, File, Fs)),
            ?assertEqual({error, eacces}, erx_svc:make(root, <<"status">>, File, Fs)),
            ?assertMatch({ok, {file, <<"ctl">>}, _, ctl}, erx_svc:make(root, <<"ctl">>, File, Fs)),
            ?assertEqual({error, eacces}, erx_svc:make(root, <<"d">>, {directory, 8#755, self()}, Fs)),
            ?assertEqual({error, eacces}, erx_svc:unlink(root, <<"status">>, file, Fs)),
            ?assertEqual({error, eacces}, erx_svc:rename(root, <<"log">>, root, <<"log2">>, Fs)),
            ?assertEqual([<<"ctl">>, <<"log">>, <<"status">>], listing(Svc))
    end.

set_file_takes_one_name_other_than_status_and_ctl(_Svc) ->
    fun() ->
            [?assertEqual({error, badarg}, erx_svc:set_file(Name, <<"x">>))
             || Name <- [<<"status">>, <<"ctl">>, <<"a/b">>, <<"..">>, <<".">>, <<>>, <<"a", 0>>, "list"]]
    end.

%% The test is the grant: it hands the write to the keeper with an alias of its own.
write_ctl(Line, Svc) ->
    Fs = fs(Svc),
    {wait, Keeper, Request} = erx_svc:write(ctl, 0, Line, Fs),
    ?assertEqual(Svc, Keeper),
    Alias = alias(),
    Keeper ! ?ERX_FS_WAIT({self(), Alias}, Request),
    Alias.

answer(Alias) ->
    receive ?ERX_FS_ANSWER(Alias, Result) -> Result
    after 2000 -> no_answer
    end.

a_ctl_write_reaches_the_handler_and_takes_its_answer(Svc) ->
    fun() ->
            ok = erx_svc:set_ctl(self()),
            ?assertEqual({error, einval}, erx_svc:write(ctl, 0, <<"a\nb">>, fs(Svc))),
            Alias1 = write_ctl(<<"boot one\n">>, Svc),
            Alias2 = write_ctl(<<"stop two">>, Svc),
            From1 = receive {erx_svc_ctl, F1, <<"boot one">>} -> F1 after 2000 -> none end,
            From2 = receive {erx_svc_ctl, F2, <<"stop two">>} -> F2 after 2000 -> none end,
            ok = erx_svc:reply(From2, {error, ebusy}),
            ok = erx_svc:reply(From1, ok),
            ?assertEqual({error, ebusy}, answer(Alias2)),
            ?assertEqual({ok, 9, 0}, answer(Alias1)),
            Alias3 = write_ctl(<<"x">>, Svc),
            From3 = receive {erx_svc_ctl, F3, <<"x">>} -> F3 after 2000 -> none end,
            ok = erx_svc:reply(From3, what),
            ?assertEqual({error, eio}, answer(Alias3)),
            %% A second reply to a write already answered reaches nothing.
            ok = erx_svc:reply(From3, ok),
            ?assertEqual(no_answer, receive ?ERX_FS_ANSWER(_, _) = Late -> Late after 100 -> no_answer end)
    end.

a_handler_that_ends_fails_its_commands_eio(Svc) ->
    fun() ->
            Test = self(),
            Handler = spawn(fun() -> receive {erx_svc_ctl, _, Line} -> Test ! {took, Line} end,
                                     receive stop -> ok end end),
            ok = erx_svc:set_ctl(Handler),
            Alias = write_ctl(<<"boot">>, Svc),
            receive {took, <<"boot">>} -> ok end,
            Handler ! stop,
            ?assertEqual({error, eio}, answer(Alias)),
            %% With no handler left, a write fails eio at once.
            ?assertEqual({error, eio}, answer(write_ctl(<<"again">>, Svc)))
    end.

%% The handler holds a command and answers nothing: status is read all the same.
a_read_does_not_wait_on_a_busy_handler(Svc) ->
    fun() ->
            ok = erx_svc:set_ctl(self()),
            ok = erx_svc:set_status([{<<"busy">>, <<"yes">>}]),
            _Alias = write_ctl(<<"slow">>, Svc),
            receive {erx_svc_ctl, _, <<"slow">>} -> ok end,
            %% The tree's process is held still: a read goes on without it.
            true = erlang:suspend_process(Svc),
            ?assertEqual(<<"busy\tyes\n">>, read_file(<<"status">>, Svc)),
            true = erlang:resume_process(Svc)
    end.
