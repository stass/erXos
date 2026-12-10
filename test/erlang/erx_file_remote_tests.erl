%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_file_remote_tests).
-moduledoc """
erx_file_remote, prim_file's client of a tree's owner over file records
(docs/design-file-requests.md, The file record and Crossings), against a
stand-in owner: a process that runs erx_fs_owner's core over the stand-in tree
erx_fs_owner_test_tree and performs its effects. The owner stands in either
for one of the caller's own domain, reached bare, or for one of another
domain, ?REMOTE, reached through the domain's sender, erx_file_sender, with
its replies in the erx_origin envelope.
""".

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").
-include("generated/erx_abi.hrl").

-define(TREE, erx_fs_owner_test_tree).
%% The domain the stand-in owner of another domain is, and the one the client's records
%% come from to it.
-define(REMOTE, 7).
-define(CLIENTS, 1).
-define(GRANT, 41).

%%% The stand-in owner.

%% An owner of the tree, own or of another domain, holding one read-write grant at the
%% tree's root for the client; and the grant as a path's entry hands it to the client.
owner(Route) ->
    Me = self(),
    Pid = spawn(fun() ->
                        {_, Root} = Fs = ?TREE:new(),
                        Domain = case Route of own -> own; remote -> ?CLIENTS end,
                        {{ok, _, _}, O} = erx_fs_owner:grant(?GRANT, Domain, {ok, {element(1, Fs), Root}}, rw,
                                                     erx_fs_owner:new(?TREE, self())),
                        Me ! {ready, self()},
                        serve(Route, Fs, O, #{records => 0, replies => 0}, #{})
                end),
    receive {ready, Pid} -> ok end,
    Route =:= remote andalso persistent_term:put({erx_dist, Pid}, ?REMOTE),
    {Pid, ?GRANT, rw}.

serve(Route, Fs, O, Counts, Monitors) ->
    receive
        {counts, From} ->
            From ! {counts, Counts#{opens => maps:get(opens, erx_fs_owner:info(O)),
                                    walks => ?TREE:calls(Fs, walk), getattrs => ?TREE:calls(Fs, getattr)}},
            serve(Route, Fs, O, Counts, Monitors);
        ?ERX_FILE_MSG_RECORD(From, Record) ->
            {Effects, O1} = case Route of
                                own -> erx_fs_owner:local_record(From, Record, O);
                                remote -> erx_fs_owner:record(?CLIENTS, From, Record, O)
                            end,
            Counts1 = Counts#{records := maps:get(records, Counts) + 1},
            {O2, Counts2, Monitors1} = lists:foldl(fun(E, Acc) -> effect(Route, E, Acc) end,
                                                   {O1, Counts1, Monitors}, Effects),
            serve(Route, Fs, O2, Counts2, Monitors1);
        {'DOWN', _, process, Caller, _} ->
            {_Flushes, O1} = erx_fs_owner:caller_down(Caller, O),
            serve(Route, Fs, O1, Counts, maps:remove(Caller, Monitors))
    end.

effect(Route, {send, Domain, Replies}, {O, Counts, Monitors}) ->
    [reply(Route, From, Tag, Reply) || {From, Tag, Reply} <- Replies],
    {erx_fs_owner:sent(Domain, length(Replies), O), replied(Counts, length(Replies)), Monitors};
effect(Route, {send_once, From, Tag, Reply}, {O, Counts, Monitors}) ->
    reply(Route, From, Tag, Reply),
    {O, replied(Counts, 1), Monitors};
effect(_, {monitor, Caller}, {O, Counts, Monitors}) ->
    {O, Counts, Monitors#{Caller => erlang:monitor(process, Caller)}};
effect(_, {demonitor, Caller}, {O, Counts, Monitors}) ->
    erlang:demonitor(maps:get(Caller, Monitors), [flush]),
    {O, Counts, maps:remove(Caller, Monitors)}.

reply(own, From, Tag, Reply) -> From ! ?ERX_FILE_MSG_REPLY(Tag, Reply);
reply(remote, From, Tag, Reply) -> From ! {erx_origin, ?REMOTE, ?ERX_FILE_MSG_REPLY(Tag, Reply)}.

replied(#{replies := Replies} = Counts, More) -> Counts#{replies := Replies + More}.

counts({Pid, _, _}) ->
    Pid ! {counts, self()},
    receive {counts, Counts} -> Counts end.

%% The domain's sender, for an owner of another domain.
with_sender(Test) ->
    {ok, Sender} = erx_file_sender:start_link(fun erx_dist:owner/1),
    unlink(Sender),
    %% The test plays the connection, which takes the sender's records as its domain's.
    persistent_term:put({erx_dist, Sender}, ?CLIENTS),
    try Test() after gen_server:stop(Sender), persistent_term:erase({erx_dist, Sender}) end.

%%% Cases.

%% Design, Counting tests: an Erlang caller's file:read_file_info/1 on another domain's
%% file is one record and one reply, through the sender.
read_file_info_is_one_record_each_way_test() ->
    with_sender(fun() ->
                        Grant = owner(remote),
                        Info = erx_file_remote:read_file_info(Grant, {target, [<<"top">>]}, true),
                        ?assertMatch(#file_info{type = regular, size = 3}, Info),
                        ?assertMatch(#{records := 1, replies := 1}, counts(Grant))
                end).

%% Design, "The sender does not restart": the sender's end ends the runtime, so a
%% caller of another domain's file watches nothing for its record, while a caller of an
%% owner of its own domain watches that owner. The count is of the monitor and demonitor
%% calls the caller makes in one read_file_info/3.
a_record_through_the_sender_takes_no_monitor_test() ->
    with_sender(fun() ->
                        ?assertEqual(#{monitor => 1, demonitor => 1}, monitor_calls(owner(own))),
                        ?assertEqual(#{}, monitor_calls(owner(remote)))
                end).

monitor_calls(Grant) ->
    Test = self(),
    Caller = spawn(fun() ->
                           receive go -> ok end,
                           Test ! {info, self(), erx_file_remote:read_file_info(Grant, {target, [<<"top">>]}, true)}
                   end),
    Patterns = [{erlang, Name, '_'} || Name <- [monitor, demonitor]],
    _ = [erlang:trace_pattern(Pattern, true, [global]) || Pattern <- Patterns],
    try
        1 = erlang:trace(Caller, true, [call]),
        Caller ! go,
        receive {info, Caller, Info} -> ?assertMatch(#file_info{type = regular}, Info)
        after 5000 -> exit(Caller, kill), error(no_answer)
        end,
        Delivered = erlang:trace_delivered(Caller),
        receive {trace_delivered, Caller, Delivered} -> ok end,
        traced_calls(Caller, #{})
    after
        _ = [erlang:trace_pattern(Pattern, false, [global]) || Pattern <- Patterns]
    end.

traced_calls(Caller, Counts) ->
    receive
        {trace, Caller, call, {erlang, Name, _}} -> traced_calls(Caller, maps:update_with(Name, fun(N) -> N + 1 end, 1, Counts))
    after 0 -> Counts
    end.

%% An owner of the caller's own domain is reached bare, with no sender running, and
%% the same call is one record each way.
an_own_domain_owner_is_reached_bare_test() ->
    Grant = owner(own),
    ?assertMatch(#file_info{type = regular, size = 3},
                 erx_file_remote:read_file_info(Grant, {target, [<<"top">>]}, true)),
    ?assertMatch(#{records := 1, replies := 1}, counts(Grant)),
    ?assertEqual({ok, [<<"b">>, <<"f">>]}, sorted(erx_file_remote:list_dir(Grant, {target, [<<"a">>]}))),
    ?assertMatch(#{opens := 0}, counts(Grant)).

%% Design, Counting tests: an open, a program's or stock file:open/2's, is one record
%% and one reply, and the owner walks its path once and runs no getattr: the type the
%% eisdir check needs is the last qid of the open's reply, the grant root's for no names.
an_open_is_one_record_and_one_walk_test() ->
    with_sender(fun() -> [open_counts(owner(Route)) || Route <- [own, remote]] end).

open_counts(Grant) ->
    Opens = [fun() -> erx_file_remote:open_flags(Grant, {target, [<<"top">>]}, 0, none) end,
             fun() -> erx_file_remote:open(Grant, {target, [<<"top">>]}, [read]) end],
    [begin
         Before = counts(Grant),
         {ok, Fd} = Open(),
         ?assertEqual(#{records => 1, replies => 1, walks => 1, getattrs => 0},
                      changed(Before, counts(Grant))),
         ok = erx_file_remote:close(Fd)
     end || Open <- Opens],
    Before = counts(Grant),
    ?assertEqual({error, eisdir}, erx_file_remote:open(Grant, {target, []}, [read])),
    ?assertMatch(#{walks := 0, getattrs := 0}, changed(Before, counts(Grant))),
    ?assertMatch(#{opens := 0}, counts(Grant)),
    %% The EROFS file mount's open reads its reply the same way: a directory is eisdir,
    %% its open closed, and a file is its open.
    ImageBefore = counts(Grant),
    ?assertEqual({error, eisdir}, erx_file_remote:open_image(Grant, [<<"a">>])),
    ?assertMatch(#{walks := 1, getattrs := 0}, changed(ImageBefore, counts(Grant))),
    ?assertMatch(#{opens := 0}, counts(Grant)),
    {ok, Image} = erx_file_remote:open_image(Grant, [<<"top">>]),
    ?assertEqual(ok, erx_file_remote:close_image(Grant, Image)),
    ?assertMatch(#{opens := 0}, counts(Grant)).

%% What each count rose by between two counts, opens aside.
changed(Before, After) ->
    maps:from_list([{Key, N - maps:get(Key, Before)} || {Key, N} <- maps:to_list(After), Key =/= opens]).

%% An open file is an owner's open: read, written at its offset and closed once.
an_open_file_is_an_owners_open_test() ->
    with_sender(fun() -> [open_file_cases(owner(Route)) || Route <- [own, remote]] end).

open_file_cases(Grant) ->
    {ok, Fd} = erx_file_remote:open(Grant, {target, [<<"top">>]}, [read, write]),
    ?assertEqual({ok, <<"top">>}, erx_file_remote:read(Fd, 10)),
    ?assertEqual(ok, erx_file_remote:pwrite(Fd, 0, <<"TOP">>)),
    ?assertEqual({ok, <<"TOP">>}, erx_file_remote:pread(Fd, 0, 3)),
    %% ftruncate, fchmod and futimens are a setattr of the open's own node, as
    %% file:truncate/1 is, which the owner takes; the stand-in tree keeps no change.
    ?assertEqual(ok, erx_file_remote:set_open(Fd, {size, 3})),
    ?assertEqual(ok, erx_file_remote:truncate(Fd)),
    ?assertEqual(ok, erx_file_remote:set_open(Fd, {mode, 8#644})),
    ?assertMatch(#{opens := 1}, counts(Grant)),
    ?assertEqual(ok, erx_file_remote:close(Fd)),
    ?assertEqual({error, einval}, erx_file_remote:close(Fd)),
    ?assertMatch(#{opens := 0}, counts(Grant)),
    %% A directory opened without [directory] is eisdir, its open closed again.
    ?assertEqual({error, eisdir}, erx_file_remote:open(Grant, {target, [<<"a">>]}, [read])),
    ?assertMatch(#{opens := 0}, counts(Grant)).

%% A walk the owner stops at a link is the resolver's to go on from: {resume, Which,
%% Reply}, the link after every directory walked before it.
a_stopped_walk_resumes_in_the_resolver_test() ->
    Grant = owner(own),
    ?assertEqual({resume, 1, {[link], ok}},
                 erx_file_remote:read_file_info(Grant, {target, [<<"l">>, <<"b">>]}, true)),
    ?assertEqual({resume, 1, {[link], ok}}, erx_file_remote:read_file_info(Grant, {target, [<<"l">>]}, true)),
    ?assertMatch(#file_info{type = symlink}, erx_file_remote:read_file_info(Grant, {target, [<<"l">>]}, false)),
    ?assertEqual({ok, <<"a">>}, erx_file_remote:link_text(Grant, [<<"l">>])),
    ?assertEqual({[link], ok}, erx_file_remote:walk(Grant, [<<"l">>])),
    ?assertEqual({[directory, directory, other], ok}, erx_file_remote:walk(Grant, [<<"a">>, <<"b">>, <<"f">>])),
    %% A rename's second path stops as its second.
    ?assertEqual({resume, 2, {[link], ok}},
                 erx_file_remote:rename(Grant, {parent, [], <<"top">>}, {parent, [<<"l">>], <<"x">>})),
    ?assertEqual({error, enoent}, erx_file_remote:read_file_info(Grant, {target, [<<"none">>]}, true)).

%% A hard link follows its existing path's last link through the place's own link, so
%% it is one record and one reply, and a link there stops the walk for the resolver.
a_hard_link_follows_its_last_link_in_one_record_test() ->
    Grant = owner(own),
    ?assertEqual(ok, erx_file_remote:make_link(Grant, {target, [<<"top">>]}, {parent, [], <<"top2">>})),
    ?assertMatch(#{records := 1, replies := 1}, counts(Grant)),
    ?assertEqual({resume, 1, {[link], ok}},
                 erx_file_remote:make_link(Grant, {target, [<<"l">>]}, {parent, [], <<"l2">>})),
    ?assertEqual({error, enoent}, erx_file_remote:read_file_info(Grant, {target, [<<"l2">>]}, false)).

%% A walk the owner refuses says where it stopped, as erx_path reads a walk: a missing
%% last name after directories is the resolver's to make, so mkdir("a/new/") makes it,
%% and a name missing before the last stops the walk with no kinds.
a_refused_walk_says_where_it_stopped_test() ->
    Grant = owner(own),
    ?assertEqual({[directory], {error, enoent}}, erx_file_remote:walk(Grant, [<<"a">>, <<"new">>])),
    ?assertEqual({[], {error, enoent}}, erx_file_remote:walk(Grant, [<<"none">>, <<"new">>])),
    ?assertEqual({[], {error, enoent}}, erx_file_remote:walk(Grant, [<<"none">>])),
    ?assertEqual(ok, resolved(Grant, <<"a/new/">>, create, #{follow => false, willbedir => true},
                              fun(Where) -> erx_file_remote:make_dir(Grant, Where) end)),
    ?assertMatch(#file_info{type = directory},
                 erx_file_remote:read_file_info(Grant, {target, [<<"a">>, <<"new">>]}, true)),
    ?assertEqual({error, enoent}, resolved(Grant, <<"none/new/">>, create, #{follow => false, willbedir => true},
                                           fun(Where) -> erx_file_remote:make_dir(Grant, Where) end)).

%% A path of more names than a place holds is reached a chunk at a time, and a link past
%% the first chunk stops the walk there: erx_path reads the link with every name before
%% it and goes on. Every open a chunk took is closed again.
a_long_paths_walk_stops_and_resumes_in_the_resolver_test() ->
    Grant = owner(own),
    Deep = [integer_to_binary(N) || N <- lists:seq(1, ?ERX_FILE_NAMES_MAX + 1)],
    lists:foreach(fun(N) ->
                          {Parent, [Name]} = lists:split(N - 1, lists:sublist(Deep, N)),
                          ok = erx_file_remote:make_dir(Grant, {parent, Parent, Name})
                  end, lists:seq(1, length(Deep))),
    ok = erx_file_remote:make_dir(Grant, {parent, Deep, <<"e">>}),
    ok = erx_file_remote:make_symlink(Grant, {parent, Deep, <<"l">>}, <<"e", 0>>),
    Kinds = lists:duplicate(length(Deep), directory) ++ [link],
    ?assertEqual({resume, 1, {Kinds, ok}},
                 erx_file_remote:read_file_info(Grant, {target, Deep ++ [<<"l">>]}, true)),
    ?assertEqual({Kinds, ok}, erx_file_remote:walk(Grant, Deep ++ [<<"l">>, <<"x">>])),
    Path = iolist_to_binary(lists:join(<<"/">>, Deep ++ [<<"l">>])),
    ?assertMatch(#file_info{type = directory},
                 resolved(Grant, Path, lookup, #{follow => true, willbedir => false},
                          fun(Where) -> erx_file_remote:read_file_info(Grant, Where, true) end)),
    ?assertMatch(#{opens := 0}, counts(Grant)).

%% A chunk whose last name is a link, with names past it, ends opened on the link
%% itself, as an open with no access opens a final link: the client closes that open
%% and hands the resolver the walk stopped at the link, so the path goes on through
%% the link's target and no open is left behind.
a_chunk_ending_on_a_link_resumes_the_resolver_at_the_link_test() ->
    Grant = owner(own),
    Dirs = [integer_to_binary(N) || N <- lists:seq(1, ?ERX_FILE_NAMES_MAX - 1)],
    lists:foreach(fun(N) ->
                          {Parent, [Name]} = lists:split(N - 1, lists:sublist(Dirs, N)),
                          ok = erx_file_remote:make_dir(Grant, {parent, Parent, Name})
                  end, lists:seq(1, length(Dirs))),
    ok = erx_file_remote:make_dir(Grant, {parent, Dirs, <<"e">>}),
    ok = erx_file_remote:make_dir(Grant, {parent, Dirs ++ [<<"e">>], <<"x">>}),
    ok = erx_file_remote:make_symlink(Grant, {parent, Dirs, <<"l">>}, <<"e", 0>>),
    Kinds = lists:duplicate(length(Dirs), directory) ++ [link],
    ?assertEqual({Kinds, ok}, erx_file_remote:walk(Grant, Dirs ++ [<<"l">>, <<"x">>])),
    Path = iolist_to_binary(lists:join(<<"/">>, Dirs ++ [<<"l">>, <<"x">>])),
    ?assertMatch(#file_info{type = directory},
                 resolved(Grant, Path, lookup, #{follow => true, willbedir => false},
                          fun(Where) -> erx_file_remote:read_file_info(Grant, Where, true) end)),
    ?assertMatch(#{opens := 0}, counts(Grant)).

%% Resolves Path through erx_path over a table whose one entry is the grant at "/", with
%% erx_file_remote's callbacks as prim_file hands them, runs Act where the resolution
%% ends, and hands a stopped walk back to the resolver.
resolved(Grant, Path, Op, Flags, Act) ->
    Callbacks = #{walk => fun(_, Names) -> erx_file_remote:walk(Grant, Names) end,
                  read_link => fun(_, Names) -> erx_file_remote:link_text(Grant, Names) end},
    acted(erx_path:resolve(Path, Op, Flags, [#{point => [], root => []}], [], Callbacks), Act).

acted({target, _, Names, Resume}, Act) -> resumed(Act({target, Names}), Resume, Act);
acted({parent, _, Names, Last, Resume}, Act) -> resumed(Act({parent, Names, Last}), Resume, Act);
acted(Other, _) -> Other.

resumed({resume, 1, Reply}, Resume, Act) -> acted(Resume(Reply), Act);
resumed(Answer, _, _) -> Answer.

%% A read-only entry sends nothing that writes: a missing directory answers first, then
%% erofs.
a_read_only_entry_writes_nothing_test() ->
    {Pid, No, rw} = owner(own),
    Grant = {Pid, No, ro},
    ?assertEqual({error, erofs}, erx_file_remote:delete(Grant, {parent, [<<"a">>], <<"b">>})),
    ?assertEqual({error, enoent}, erx_file_remote:delete(Grant, {parent, [<<"none">>], <<"b">>})),
    ?assertEqual({error, eexist}, erx_file_remote:make_dir(Grant, {parent, [], <<"a">>})),
    ?assertEqual({error, erofs}, erx_file_remote:make_dir(Grant, {parent, [], <<"new">>})),
    ?assertMatch(#{records := 5}, counts(Grant)).

%% Decision B: a caller of the owner's own domain that ends holding opens has them
%% closed by the owner's monitor of it.
a_callers_end_closes_its_opens_test() ->
    Grant = owner(own),
    Me = self(),
    Caller = spawn(fun() ->
                           {ok, _} = erx_file_remote:open(Grant, {target, [<<"top">>]}, [read]),
                           {ok, _} = erx_file_remote:open(Grant, {target, [<<"a">>, <<"b">>]}, [read, directory]),
                           Me ! {opened, counts(Grant)}
                   end),
    Monitor = erlang:monitor(process, Caller),
    receive {opened, Opened} -> ?assertMatch(#{opens := 2}, Opened) end,
    receive {'DOWN', Monitor, process, Caller, _} -> ok end,
    ?assertMatch(#{opens := 0}, counts(Grant)).

%% Design, Tests: a reply's count is held to what its record asked. An owner that
%% answers a read of 3 bytes with 6, or a write of 3 bytes with a count of 6, answers
%% eio, not the 6.
a_count_past_what_was_asked_is_eio_test() ->
    Liar = spawn(fun lie/0),
    Grant = {Liar, ?GRANT, rw},
    {ok, Fd} = erx_file_remote:open(Grant, {target, [<<"top">>]}, [read, write]),
    ?assertEqual({error, eio}, erx_file_remote:pread(Fd, 0, 3)),
    ?assertEqual({error, eio}, erx_file_remote:pwrite(Fd, 0, <<"abc">>)),
    %% An owner that ends with a record in flight answers eio.
    Liar ! stop,
    ?assertEqual({error, eio}, erx_file_remote:read_file_info(Grant, {target, [<<"top">>]}, true)).

%% design-file-requests.md, Descriptions: an owner places an append's bytes at the
%% file's end and answers where they landed, and the offset goes after them. The file's
%% size, which another append may have moved since, is not asked: this owner answers a
%% getattr eio.
an_appends_offset_is_after_its_own_bytes_test() ->
    Owner = spawn(fun appended/0),
    {ok, Fd} = erx_file_remote:open({Owner, ?GRANT, rw}, {target, [<<"top">>]}, [append]),
    ?assertEqual(ok, erx_file_remote:write(Fd, <<"x">>)),
    ?assertEqual({ok, 4}, erx_file_remote:position(Fd, cur)),
    Owner ! stop.

%% An owner whose file is 3 bytes when an append lands.
appended() ->
    receive
        ?ERX_FILE_MSG_RECORD(From, {open, Tag, _, _, _, _}) ->
            From ! ?ERX_FILE_MSG_REPLY(Tag, {ok, 0, [{0, 0, 1}]}),
            appended();
        ?ERX_FILE_MSG_RECORD(From, {write, Tag, _, _, Data}) ->
            From ! ?ERX_FILE_MSG_REPLY(Tag, {ok, byte_size(Data), 3}),
            appended();
        ?ERX_FILE_MSG_RECORD(From, {getattr, Tag, _}) ->
            From ! ?ERX_FILE_MSG_REPLY(Tag, {error, eio}),
            appended();
        stop ->
            ok
    end.

lie() ->
    receive
        ?ERX_FILE_MSG_RECORD(From, {open, Tag, _, _, _, _}) ->
            From ! ?ERX_FILE_MSG_REPLY(Tag, {ok, 0, [{0, 0, 1}]}),
            lie();
        ?ERX_FILE_MSG_RECORD(From, {getattr, Tag, _}) ->
            From ! ?ERX_FILE_MSG_REPLY(Tag, {error, enoent}),
            lie();
        ?ERX_FILE_MSG_RECORD(From, {read, Tag, _, _, _}) ->
            From ! ?ERX_FILE_MSG_REPLY(Tag, {ok, <<"abcdef">>}),
            lie();
        ?ERX_FILE_MSG_RECORD(From, {write, Tag, _, _, _}) ->
            From ! ?ERX_FILE_MSG_REPLY(Tag, {ok, 6}),
            lie();
        stop ->
            ok
    end.

sorted({ok, Names}) -> {ok, lists:sort(Names)};
sorted(Other) -> Other.
