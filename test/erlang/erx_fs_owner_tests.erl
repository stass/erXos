%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_owner_tests).
-moduledoc """
The owner's record core, erx_fs_owner (docs/design-file-requests.md#trees), on
the stand-in tree erx_fs_owner_test_tree. Each case plays the shell: it hands
the core records and performs the effects it returns by hand, taking every
reply unless the case stands for a connection that refuses them.
""".

-include_lib("eunit/include/eunit.hrl").

-define(TREE, erx_fs_owner_test_tree).

%% A record on work entry 0, for a case that takes every reply before the next.
r(Operation, Fields) -> r(Operation, 0, Fields).
r(Operation, Entry, Fields) -> list_to_tuple([Operation, {work, Entry, 0} | Fields]).
%% A record on wait entry Entry, as its sender sends one its owner answered held.
w(Operation, Entry, Fields) -> list_to_tuple([Operation, {wait, Entry, 0} | Fields]).

%% The shell a core of these cases is run by, which stands for the owner's process: a
%% process other than the test, which erx_fs_owner_test_tree's pipe names its keeper.
shell() -> spawn(fun() -> ok end).

%% A new core with Grants. The test process stands for domain 1's sender in the cases
%% that hand the core a record from self() (erx_dist's stand-in, owner/1).
new(Grants) ->
    persistent_term:put({erx_dist, self()}, 1),
    {_, Root} = Fs = ?TREE:new(),
    Owner = lists:foldl(fun({No, Domain, Rights, Names}, O) ->
                                {ok, Ino} = ?TREE:ino(Fs, Names),
                                {{ok, _, _}, O1} = erx_fs_owner:grant(No, Domain, {ok, {element(1, Fs), Ino}},
                                                              Rights, O),
                                O1
                        end, erx_fs_owner:new(?TREE, shell()), Grants),
    {Fs, Root, Owner}.

%% One record's reply from Domain's sender, with every reply of the domain taken.
call(Domain, Record, O) ->
    case erx_fs_owner:record(Domain, domain_pid(Domain), Record, O) of
        {[{send, Domain, Replies}], O1} ->
            {_, Tag, Reply} = lists:last(Replies),
            Tag = element(2, Record),
            {Reply, erx_fs_owner:sent(Domain, length(Replies), O1)};
        {[{send_once, _, _, Reply}], O1} ->
            {Reply, O1}
    end.

reply(Domain, Record, O) ->
    element(1, call(Domain, Record, O)).

open(Domain, Place, Access, O) ->
    open(Domain, Place, Access, [], O).

open(Domain, Place, Access, Flags, O) ->
    {{ok, N, _}, O1} = call(Domain, r(open, [Place, Access, Flags, 0]), O),
    {N, O1}.

ino({ok, #{qid := {_, _, Ino}}}) -> Ino.

%% A pid of domain D's node, as erx_dist's stand-in reads D from it.
domain_pid(D) ->
    binary_to_term(<<131, 88, 119, 9, "d@erxos11", 1:32, 0:32, D:32>>).

%% Design F1: a record's reply goes only to a sender of the domain the record came
%% from. Domain 1 names domain 2's sender as the one its replies go to, on a record of
%% its own grant and on a record that does not decode: nothing goes to that sender, no
%% row is taken, and each is counted refused. Domain 2's own record on the same entry
%% is answered to its sender.
a_record_naming_another_domains_sender_is_answered_to_no_one_test() ->
    {_, _, O0} = new([{11, 1, rw, []}, {21, 2, rw, []}]),
    Other = domain_pid(2),
    {Effects, O1} = erx_fs_owner:record(1, Other, r(getattr, [{grant, 11, [], follow}]), O0),
    ?assertEqual([], Effects),
    {Malformed, O2} = erx_fs_owner:record(1, Other, nonsense, O1),
    ?assertEqual([], Malformed),
    ?assertMatch(#{rows := 0, refused := 2}, erx_fs_owner:info(O2)),
    ?assertMatch({[{send, 2, [{Other, {work, 0, 0}, {ok, _}}]}], _},
                 erx_fs_owner:record(2, Other, r(getattr, [{grant, 21, [], follow}]), O2)).

%% Design, Tests: "A record past the owner's limit". The domain's connection
%% refuses its replies, so its rows stay; one more record on a held entry is
%% answered eagain at once, takes no row and is counted, and the other
%% domain's records go on. The held replies go out in order once the lane is
%% ready.
a_record_past_the_owners_limit_test() ->
    {_, _, O0} = new([{11, 1, rw, []}, {21, 2, rw, []}]),
    Getattr = fun(Entry) -> r(getattr, Entry, [{grant, 11, [], follow}]) end,
    {[{send, 1, [_]}], O1} = erx_fs_owner:record(1, self(), Getattr(0), O0),
    Blocked = erx_fs_owner:sent(1, 0, O1),
    Full = lists:foldl(fun(Entry, O) ->
                               {[], O2} = erx_fs_owner:record(1, self(), Getattr(Entry), O),
                               O2
                       end, Blocked, lists:seq(1, 15)),
    ?assertMatch(#{rows := 16, refused := 0}, erx_fs_owner:info(Full)),
    Past = {getattr, {work, 3, 1}, {grant, 11, [], follow}},
    Me = self(),
    {Refused, O3} = erx_fs_owner:record(1, Me, Past, Full),
    ?assertEqual([{send_once, Me, {work, 3, 1}, {error, eagain}}], Refused),
    ?assertMatch(#{rows := 16, refused := 1}, erx_fs_owner:info(O3)),
    ?assertMatch({ok, _}, reply(2, r(getattr, [{grant, 21, [], follow}]), O3)),
    {[{send, 1, Held}], O4} = erx_fs_owner:lane_ready(1, O3),
    ?assertEqual([{work, E, 0} || E <- lists:seq(0, 15)], [Tag || {_, Tag, _} <- Held]),
    ?assertMatch(#{rows := 0}, erx_fs_owner:info(erx_fs_owner:sent(1, 16, O4))).

%% Design, Tests: "Grants are their domain's". Domain 1 holds the tree's top
%% read-write (11) and sub read-only (12); domain 2 holds the top (21).
grants_are_their_domains_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}, {12, 1, ro, [<<"sub">>]}, {21, 2, rw, []}]),
    {ok, Sub} = ?TREE:ino(Fs, [<<"sub">>]),
    ?assertEqual(Sub, ino(reply(1, r(getattr, [{grant, 12, [], follow}]), O0))),
    %% Nothing above the narrower grant's root, and no write through it.
    ?assertEqual({error, enoent}, reply(1, r(getattr, [{grant, 12, [<<"a">>], follow}]), O0)),
    ?assertEqual({error, erofs}, reply(1, r(mkdir, [{grant, 12, [], follow}, <<"x">>, 8#755, false]), O0)),
    ?assertEqual({error, erofs}, reply(1, r(open, [{grant, 12, [<<"s">>], follow}, write, [], 0]), O0)),
    {Narrow, O1} = open(1, {grant, 12, [<<"s">>], follow}, read, O0),
    {Wide, O2} = open(1, {grant, 11, [<<"top">>], follow}, read, O1),
    %% Another domain's numbers reach none of domain 1's rows.
    ?assertEqual({error, eacces}, reply(2, r(getattr, [{grant, 12, [], follow}]), O2)),
    ?assertEqual({error, eacces}, reply(2, r(getattr, [{grant, 11, [], follow}]), O2)),
    ?assertEqual({error, eio}, reply(2, r(read, [Wide, 0, 10]), O2)),
    %% Taking the narrower grant back ends its opens and leaves the other's.
    {[], O3} = erx_fs_owner:revoke(12, O2),
    ?assertEqual({error, eio}, reply(1, r(read, [Narrow, 0, 10]), O3)),
    ?assertEqual(ok, reply(1, r(close, [Narrow]), O3)),
    ?assertEqual({ok, <<"top">>}, reply(1, r(read, [Wide, 0, 10]), O3)),
    %% Made again, it is a new number, and the old one reaches nothing.
    {{ok, _, _}, O4} = erx_fs_owner:grant(13, 1, {ok, {element(1, Fs), Sub}}, ro, O3),
    ?assertEqual({error, eacces}, reply(1, r(getattr, [{grant, 12, [], follow}]), O4)),
    ?assertEqual(Sub, ino(reply(1, r(getattr, [{grant, 13, [], follow}]), O4))).

%% A lock needs the access fcntl asks of a descriptor, ebadf without: a write lock one
%% for writing, which no open through a read-only grant has (F5), and a read lock one for
%% reading. A lock its open allows reaches the run, where locks are not served yet.
a_lock_needs_its_opens_access_test() ->
    {_, _, O0} = new([{12, 1, ro, [<<"sub">>]}, {11, 1, rw, []}]),
    {Narrow, O1} = open(1, {grant, 12, [<<"s">>], follow}, read, O0),
    {Reading, O2} = open(1, {grant, 11, [<<"top">>], follow}, read, O1),
    {Writing, O3} = open(1, {grant, 11, [<<"top">>], follow}, write, O2),
    Lock = fun(Open, Type) -> reply(1, r(lock, [Open, Type, 0, 0, 42, false]), O3) end,
    ?assertEqual({error, ebadf}, Lock(Narrow, wrlck)),
    ?assertEqual({error, enotsup}, Lock(Narrow, rdlck)),
    ?assertEqual({error, ebadf}, Lock(Reading, wrlck)),
    ?assertEqual({error, enotsup}, Lock(Writing, wrlck)),
    ?assertEqual({error, ebadf}, Lock(Writing, rdlck)).

%% Design, Tests: "An owner serves a record in one message", the model half: a
%% three-name path is one record, one reply and no open; a walk that meets a
%% link short of its names runs nothing and says where it stopped.
a_stopped_walk_runs_nothing_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {ok, F} = ?TREE:ino(Fs, [<<"a">>, <<"b">>, <<"f">>]),
    {Reply, O1} = call(1, r(getattr, [{grant, 11, [<<"a">>, <<"b">>, <<"f">>], follow}]), O0),
    ?assertEqual(F, ino(Reply)),
    ?assertMatch(#{opens := 0, rows := 0}, erx_fs_owner:info(O1)),
    Getattrs = ?TREE:calls(Fs, getattr),
    QL = ?TREE:qids(Fs, [<<"l">>]),
    ?assertEqual({walked, place, 0, link, QL},
                 reply(1, r(getattr, [{grant, 11, [<<"l">>, <<"b">>, <<"f">>], follow}]), O1)),
    ?assertEqual(Getattrs, ?TREE:calls(Fs, getattr)),
    %% A final link the place follows stops the walk at it, running nothing, for every
    %% record; one it does not follow is the node itself, and an open with an access
    %% mode answers emlink there, as FreeBSD's vn_open_vnode does.
    [?assertEqual({walked, place, 0, link, QL}, reply(1, r(Op, [{grant, 11, [<<"l">>], follow} | Rest]), O1))
     || {Op, Rest} <- [{getattr, []}, {open, [read, [], 0]}, {open, [none, [], 0]}, {readlink, []},
                       {setattr, [#{mode => 8#600}]}, {link, [{grant, 11, [], follow}, <<"h">>]}]],
    ?assertEqual(Getattrs, ?TREE:calls(Fs, getattr)),
    ?assertEqual(0, ?TREE:calls(Fs, setattr)),
    ?assertMatch({ok, #{qid := {16#02, _, _}}}, reply(1, r(getattr, [{grant, 11, [<<"l">>], nofollow}]), O1)),
    ?assertEqual({error, emlink}, reply(1, r(open, [{grant, 11, [<<"l">>], nofollow}, read, [], 0]), O1)),
    ?assertEqual({error, emlink}, reply(1, r(open, [{grant, 11, [<<"l">>], nofollow}, write, [create], 0]), O1)),
    %% An open with no access of the link itself holds it: a place from it with no names
    %% that follows meets the link at its start, eloop, and one that does not reads it.
    {Held, O2} = open(1, {grant, 11, [<<"l">>], nofollow}, none, O1),
    ?assertEqual({error, eloop}, reply(1, r(getattr, [{open, Held, [], follow}]), O2)),
    ?assertEqual({error, eloop}, reply(1, r(open, [{open, Held, [], follow}, read, [], 0]), O2)),
    ?assertEqual({error, emlink}, reply(1, r(open, [{open, Held, [], nofollow}, read, [], 0]), O2)),
    ?assertMatch({ok, _}, reply(1, r(readlink, [{open, Held, [], nofollow}]), O2)),
    ?assertEqual({walked, to, 0, link, QL},
                 reply(1, r(rename, [{grant, 11, [<<"a">>], follow}, <<"f">>, {grant, 11, [<<"l">>, <<"b">>], follow},
                                     <<"g">>]), O1)),
    ?assertEqual(0, ?TREE:calls(Fs, rename)).

%% A remove from an open with no access checks first that the name it was
%% walked by still names its node: a file renamed away and another made in its
%% place is not removed.
remove_checks_its_walked_name_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {Path, O1} = open(1, {grant, 11, [<<"a">>, <<"f">>], follow}, none, O0),
    {ok, O2} = call(1, r(rename, [{grant, 11, [<<"a">>], follow}, <<"f">>, {grant, 11, [<<"a">>], follow}, <<"g">>]), O1),
    {_, O3} = open(1, {grant, 11, [<<"a">>, <<"f">>], follow}, write, [create], O2),
    {Removed, O4} = call(1, r(remove, [Path]), O3),
    ?assertEqual({error, enoent}, Removed),
    ?assertMatch({ok, _}, ?TREE:ino(Fs, [<<"a">>, <<"f">>])),
    ?assertMatch({ok, _}, ?TREE:ino(Fs, [<<"a">>, <<"g">>])),
    %% One walked to the name that names it removes it, and ends.
    {Path2, O5} = open(1, {grant, 11, [<<"a">>, <<"g">>], follow}, none, O4),
    {ok, O6} = call(1, r(remove, [Path2]), O5),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"a">>, <<"g">>])),
    ?assertEqual(ok, reply(1, r(close, [Path2]), O6)),
    %% An ordinary open is not removed by an open's remove.
    {Io, O7} = open(1, {grant, 11, [<<"top">>], follow}, read, O6),
    ?assertEqual({error, ebadf}, reply(1, r(remove, [Io]), O7)).

%% A rename_open checks the walked name as a remove does, then moves the node
%% and keeps the open, which records its new name: a remove after it removes
%% the file under that name. A file renamed away and another made in its place
%% is not moved; an ordinary open is ebadf and the grant's root exdev.
rename_open_checks_and_records_its_walked_name_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {Path, O1} = open(1, {grant, 11, [<<"a">>, <<"f">>], follow}, none, O0),
    {ok, O2} = call(1, r(rename_open, [Path, {grant, 11, [<<"a">>], follow}, <<"g">>]), O1),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"a">>, <<"f">>])),
    {ok, O3} = call(1, r(remove, [Path]), O2),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"a">>, <<"g">>])),
    {Moved, O4} = open(1, {grant, 11, [<<"top">>], follow}, none, O3),
    {ok, O5} = call(1, r(rename, [{grant, 11, [], follow}, <<"top">>, {grant, 11, [], follow}, <<"was">>]), O4),
    {_, O6} = open(1, {grant, 11, [<<"top">>], follow}, write, [create], O5),
    ?assertEqual({error, enoent}, reply(1, r(rename_open, [Moved, {grant, 11, [<<"a">>], follow}, <<"k">>]), O6)),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"a">>, <<"k">>])),
    ?assertMatch({ok, _}, ?TREE:ino(Fs, [<<"top">>])),
    {Io, O7} = open(1, {grant, 11, [<<"was">>], follow}, read, O6),
    ?assertEqual({error, ebadf}, reply(1, r(rename_open, [Io, {grant, 11, [], follow}, <<"k">>]), O7)),
    {Root, O8} = open(1, {grant, 11, [], follow}, none, O7),
    ?assertEqual({error, exdev}, reply(1, r(rename_open, [Root, {grant, 11, [], follow}, <<"k">>]), O8)).

%% A rename_open across directories keeps the open's one hold: it takes no
%% second hold and clunks none, and every node a step walked is forgotten at
%% the end of that step, the directories the open names included; its remove
%% clunks the hold once.
rename_open_keeps_its_hold_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {Path, O1} = open(1, {grant, 11, [<<"a">>, <<"f">>], follow}, none, O0),
    {ok, A} = ?TREE:ino(Fs, [<<"a">>]),
    {ok, B} = ?TREE:ino(Fs, [<<"a">>, <<"b">>]),
    {ok, F} = ?TREE:ino(Fs, [<<"a">>, <<"f">>]),
    ?assertEqual(1, ?TREE:forgets(Fs, A)),
    {ok, O2} = call(1, r(rename_open, [Path, {grant, 11, [<<"a">>, <<"b">>], follow}, <<"g">>]), O1),
    ?assertEqual({1, 0}, {?TREE:calls(Fs, hold), ?TREE:clunks(Fs, {held, F})}),
    ?assertEqual({2, 1}, {?TREE:forgets(Fs, A), ?TREE:forgets(Fs, B)}),
    {ok, _} = call(1, r(remove, [Path]), O2),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"a">>, <<"b">>, <<"g">>])),
    ?assertEqual({1, 1}, {?TREE:clunks(Fs, {held, F}), ?TREE:forgets(Fs, B)}).

%% A place names a directory for the records that change names in one: an open
%% on a directory renames within it, as renameat does, and one on a file, or a
%% file reached by names, is enotdir before the tree sees it; so is a readdir
%% through a file's open.
a_directory_place_is_a_directory_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {A, O1} = open(1, {grant, 11, [<<"a">>], follow}, none, O0),
    {ok, F} = ?TREE:ino(Fs, [<<"a">>, <<"f">>]),
    {ok, O2} = call(1, r(rename, [{open, A, [], follow}, <<"f">>, {grant, 11, [], follow}, <<"h">>]), O1),
    ?assertEqual({ok, F}, ?TREE:ino(Fs, [<<"h">>])),
    {H, O3} = open(1, {grant, 11, [<<"h">>], follow}, none, O2),
    ?assertEqual({error, enotdir}, reply(1, r(rename, [{open, H, [], follow}, <<"h">>, {grant, 11, [], follow}, <<"x">>]), O3)),
    ?assertEqual({error, enotdir}, reply(1, r(mkdir, [{grant, 11, [<<"top">>], follow}, <<"x">>, 8#755, false]), O3)),
    {Top, O4} = open(1, {grant, 11, [<<"top">>], follow}, read, O3),
    ?assertEqual({error, enotdir}, reply(1, r(readdir, [Top, 0, 4096]), O4)),
    ?assertEqual(0, ?TREE:calls(Fs, readdir) + ?TREE:calls(Fs, make)),
    ?assertEqual({error, eexist}, reply(1, r(open, [{open, Top, [], follow}, read, [create, excl], 0]), O4)).

%% An open's access decides what goes through it (EBADF), and an open with no
%% access serves no read, write or readdir.
opens_answer_their_access_test() ->
    {_, _, O0} = new([{11, 1, rw, []}]),
    {R, O1} = open(1, {grant, 11, [<<"top">>], follow}, read, O0),
    {W, O2} = open(1, {grant, 11, [<<"top">>], follow}, write, O1),
    {N, O3} = open(1, {grant, 11, [<<"top">>], follow}, none, O2),
    {D, O4} = open(1, {grant, 11, [<<"a">>], follow}, read, [directory], O3),
    ?assertEqual({error, ebadf}, reply(1, r(read, [W, 0, 3]), O4)),
    ?assertEqual({error, ebadf}, reply(1, r(write, [R, 0, <<"x">>]), O4)),
    ?assertEqual({error, ebadf}, reply(1, r(read, [N, 0, 3]), O4)),
    ?assertEqual({error, ebadf}, reply(1, r(write, [N, 0, <<"x">>]), O4)),
    ?assertEqual({error, ebadf}, reply(1, r(readdir, [N, 0, 4096]), O4)),
    {{ok, 3, 0}, O5} = call(1, r(write, [W, 0, <<"TOP">>]), O4),
    ?assertEqual({ok, <<"TOP">>}, reply(1, r(read, [R, 0, 10]), O5)),
    ?assertMatch({ok, [{_, 1, 0, <<"b">>}, {_, 2, 0, <<"f">>}]}, reply(1, r(readdir, [D, 0, 4096]), O5)),
    %% A count no entry fits is einval, as getdents answers.
    ?assertEqual({error, einval}, reply(1, r(readdir, [D, 0, 24]), O5)),
    ?assertEqual({error, einval}, reply(1, r(setattr, [{open, R, [], follow}, #{size => 0}]), O5)),
    ?assertEqual(ok, reply(1, r(setattr, [{open, W, [], follow}, #{size => 0}]), O5)),
    ?assertEqual({error, enotdir}, reply(1, r(open, [{grant, 11, [<<"top">>], follow}, read, [directory], 0]), O5)),
    ?assertEqual({error, einval}, reply(1, r(open, [{grant, 11, [<<"top">>], follow}, none, [trunc], 0]), O5)),
    ?assertEqual({error, eexist}, reply(1, r(open, [{grant, 11, [<<"top">>], follow}, write, [create, excl], 0]), O5)),
    %% An open with no access opens its node with an access and no names.
    {R2, O6} = open(1, {open, N, [], follow}, read, O5),
    ?assertEqual({ok, <<"TOP">>}, reply(1, r(read, [R2, 0, 10]), O6)).

%% A grant holds at most opens_max opens; one more is EMFILE until one closes.
opens_per_grant_are_bounded_test() ->
    {_, _, O0} = new([{11, 1, rw, []}, {12, 1, rw, []}]),
    Max = erx_fs_owner:opens_max(),
    {Opens, Full} = lists:mapfoldl(fun(_, O) -> open(1, {grant, 11, [<<"top">>], follow}, read, O) end,
                                   O0, lists:seq(1, Max)),
    Open = r(open, [{grant, 11, [<<"top">>], follow}, read, [], 0]),
    ?assertEqual({error, emfile}, reply(1, Open, Full)),
    ?assertMatch({ok, _, _}, reply(1, r(open, [{grant, 12, [<<"top">>], follow}, read, [], 0]), Full)),
    ?assertEqual({error, emfile}, reply(1, r(open, [{grant, 11, [<<"top">>], follow}, none, [], 0]), Full)),
    {ok, Closed} = call(1, r(close, [hd(Opens)]), Full),
    ?assertMatch({ok, _, _}, reply(1, Open, Closed)).

%% A mkdir with hold answers an open with no access of the directory it made,
%% which counts against the same bound: at the bound it is refused emfile and
%% makes nothing. The open is held as an open's walk holds its node: a remove
%% through it removes the directory by the name it was made under.
a_held_mkdir_answers_its_open_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {{ok, Dir, Qid}, O1} = call(1, r(mkdir, [{grant, 11, [], follow}, <<"held">>, 8#755, true]), O0),
    ?assertMatch({ok, #{qid := Qid}}, reply(1, r(getattr, [{open, Dir, [], follow}]), O1)),
    {ok, O2} = call(1, r(remove, [Dir]), O1),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"held">>])),
    {_, Full} = lists:mapfoldl(fun(_, O) -> open(1, {grant, 11, [<<"top">>], follow}, none, O) end,
                               O2, lists:seq(1, erx_fs_owner:opens_max())),
    ?assertEqual({error, emfile}, reply(1, r(mkdir, [{grant, 11, [], follow}, <<"spent">>, 8#755, true]), Full)),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"spent">>])),
    ?assertMatch({ok, _}, reply(1, r(mkdir, [{grant, 11, [], follow}, <<"spent">>, 8#755, false]), Full)).

%% A mkdir with hold whose hold the tree refuses leaves no directory: the owner
%% unlinks the one it made before it answers the refusal.
a_held_mkdir_whose_hold_fails_leaves_nothing_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    ?TREE:refuse_holds(Fs),
    ?assertEqual({error, enfile}, reply(1, r(mkdir, [{grant, 11, [], follow}, <<"unheld">>, 8#755, true]), O0)),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"unheld">>])),
    ?assertMatch({ok, _}, reply(1, r(mkdir, [{grant, 11, [], follow}, <<"unheld">>, 8#755, false]), O0)).

%% Opens with no access count against the same bound.
opens_with_no_access_are_bounded_test() ->
    {_, _, O0} = new([{11, 1, rw, []}]),
    {_, Full} = lists:mapfoldl(fun(_, O) -> open(1, {grant, 11, [<<"top">>], follow}, none, O) end,
                               O0, lists:seq(1, erx_fs_owner:opens_max())),
    ?assertEqual({error, emfile}, reply(1, r(open, [{grant, 11, [<<"top">>], follow}, none, [], 0]), Full)).

%% A read its tree's keeper holds is a row until the keeper answers or ends;
%% taking its grant back flushes the keeper, whose answer is the read's reply,
%% and the grant and its open go only after it.
a_keepers_wait_is_a_row_test() ->
    {_, _, O0} = new([{11, 1, rw, []}]),
    {P, O1} = open(1, {grant, 11, [<<"p">>], follow}, read, O0),
    Me = self(),
    Read = w(read, 0, [P, 0, 10]),
    Tag = element(2, Read),
    {[{wait, 1, Tag, Me, {read, _, 10}}], O2} = erx_fs_owner:record(1, Me, Read, O1),
    Alias = make_ref(),
    O3 = erx_fs_owner:waiting(1, Tag, Alias, O2),
    ?assertMatch(#{rows := 1}, erx_fs_owner:info(O3)),

    {[{send, 1, [{Me, Tag, {ok, <<"x">>}}]}], O4} = erx_fs_owner:answered(Alias, {ok, <<"x">>}, O3),
    ?assertEqual({[], O4}, erx_fs_owner:answered(Alias, {ok, <<"late">>}, O4)),
    O5 = erx_fs_owner:sent(1, 1, O4),
    %% A keeper's answer outside the read's shapes is eio; its end is eio too.
    {_, O6} = erx_fs_owner:record(1, Me, Read, O5),
    Alias2 = make_ref(),
    {[{send, 1, [{Me, Tag, {error, eio}}]}], O7} =
        erx_fs_owner:answered(Alias2, {ok, <<"much too long">>}, erx_fs_owner:waiting(1, Tag, Alias2, O6)),
    {_, O8} = erx_fs_owner:record(1, Me, Read, erx_fs_owner:sent(1, 1, O7)),
    Alias3 = make_ref(),
    {[{send, 1, [{Me, Tag, {error, eio}}]}], O9} =
        erx_fs_owner:keeper_down(Alias3, erx_fs_owner:waiting(1, Tag, Alias3, O8)),
    {_, O10} = erx_fs_owner:record(1, Me, Read, erx_fs_owner:sent(1, 1, O9)),
    Alias4 = make_ref(),
    {Ended, O11} = erx_fs_owner:revoke(11, erx_fs_owner:waiting(1, Tag, Alias4, O10)),
    ?assertEqual([{flush, Me, Alias4}], Ended),
    ?assertMatch(#{grants := 1, opens := 1, rows := 1}, erx_fs_owner:info(O11)),
    ?assertEqual({error, eacces}, reply(1, r(getattr, 1, [{grant, 11, [], follow}]), O11)),
    {[{send, 1, [{Me, Tag, {error, eintr}}]}], O12} = erx_fs_owner:answered(Alias4, {error, eintr}, O11),
    ?assertMatch(#{grants := 0, opens := 0, rows := 0}, erx_fs_owner:info(erx_fs_owner:sent(1, 1, O12))).

%% A read or a write its tree answers work for, a disk's, is handed to its keeper
%% on the entry it came on, a work entry too, and answered by the keeper alone: one
%% round trip (docs/design-file-requests.md#admission). A pipe's read, which waits
%% for an event, is answered held on a work entry and given to no keeper.
work_stays_on_the_entry_it_came_on_test() ->
    {_, _, O0} = new([{11, 1, rw, []}]),
    Me = self(),
    {D, O1} = open(1, {grant, 11, [<<"d">>], follow}, rdwr, O0),
    Write = r(write, 1, [D, 0, <<"bytes">>]),
    Tag = element(2, Write),
    {[{wait, 1, Tag, Me, {write, _, <<"bytes">>}}], O2} = erx_fs_owner:record(1, Me, Write, O1),
    Alias = make_ref(),
    O3 = erx_fs_owner:waiting(1, Tag, Alias, O2),
    ?assertEqual({[{send, 1, [{Me, Tag, {ok, 5, 0}}]}], O3},
                 setelement(2, erx_fs_owner:answered(Alias, {ok, 5, 0}, O3), O3)),
    {P, O4} = open(1, {grant, 11, [<<"p">>], follow}, read, O3),
    ?assertEqual(held, reply(1, r(read, 2, [P, 0, 10]), O4)).

%% A keeper that is the owner itself would never answer, as the owner answers no wait
%% of its own: a read its tree hands to the owner's shell is answered eio at once and
%% holds no row. erx_fs_owner_test_tree's pipe names the calling process its keeper,
%% here the test, which is this core's shell and domain 1's sender (new/1).
a_keeper_that_is_the_owner_is_answered_eio_test() ->
    Me = self(),
    persistent_term:put({erx_dist, Me}, 1),
    {Tab, _} = Fs = ?TREE:new(),
    {ok, Root} = ?TREE:ino(Fs, []),
    {{ok, _, _}, O0} = erx_fs_owner:grant(11, 1, {ok, {Tab, Root}}, rw, erx_fs_owner:new(?TREE, Me)),
    {P, O1} = open(1, {grant, 11, [<<"p">>], follow}, read, O0),
    Read = r(read, [P, 0, 10]),
    Tag = element(2, Read),
    ?assertMatch({[{send, 1, [{Me, Tag, {error, eio}}]}], _}, erx_fs_owner:record(1, Me, Read, O1)).

%% A domain's end ends its grants, opens and records, sends nothing to it, and
%% flushes the keepers of its records; a held read keeps its open until its
%% keeper answers, to no one; another domain's rows stay.
a_domains_end_ends_its_rows_test() ->
    {_, _, O0} = new([{11, 1, rw, []}, {21, 2, rw, []}]),
    {P, O1} = open(1, {grant, 11, [<<"p">>], follow}, read, O0),
    {_, O2} = open(2, {grant, 21, [<<"top">>], follow}, read, O1),
    Read = w(read, 0, [P, 0, 10]),
    {[{wait, 1, Tag, Keeper, _}], O3} = erx_fs_owner:record(1, self(), Read, O2),
    Alias = make_ref(),
    {Ended, O4} = erx_fs_owner:domain_down(1, erx_fs_owner:waiting(1, Tag, Alias, O3)),
    ?assertEqual([{flush, Keeper, Alias}], Ended),
    ?assertMatch(#{grants := 2, opens := 2, rows := 1}, erx_fs_owner:info(O4)),
    {[], O5} = erx_fs_owner:keeper_down(Alias, O4),
    ?assertMatch(#{grants := 1, opens := 1, rows := 0, domains := 1}, erx_fs_owner:info(O5)),
    ?assertEqual({error, eacces}, reply(1, r(getattr, [{grant, 11, [], follow}]), O5)).

%% A record outside the grammar is einval and counted, a cancel finds no
%% waiting lock, a lock is not served yet, and a reply the connection refused
%% with no row is counted as lost.
refusals_are_counted_test() ->
    {_, _, O0} = new([{11, 1, rw, []}]),
    Me = self(),
    {[{send_once, Me, {work, 0, 0}, {error, einval}}], O1} =
        erx_fs_owner:record(1, Me, {getattr, {work, 0, 0}, {grant, 11, [<<"..">>], follow}}, O0),
    {[{send_once, Me, none, {error, einval}}], O2} = erx_fs_owner:record(1, Me, nonsense, O1),
    ?assertEqual({[], O2}, erx_fs_owner:record(1, Me, {cancel, {wait, 0, 0}}, O2)),
    ?assertMatch(#{refused := 2, lost := 0}, erx_fs_owner:info(O2)),
    ?assertMatch(#{lost := 1}, erx_fs_owner:info(erx_fs_owner:lost(O2))),
    {Open, O3} = open(1, {grant, 11, [<<"top">>], follow}, rdwr, O2),
    ?assertEqual({error, enotsup}, reply(1, {lock, {wait, 0, 0}, Open, wrlck, 0, 0, 1, true}, O3)).

%% Creates and writes through an own open, and the tree forgets every node the
%% owner walked or made at the end of the open's step: the open's handle alone
%% keeps its node, so its close clunks the handle and forgets nothing.
an_open_holds_only_its_nodes_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {W, O1} = open(1, {grant, 11, [<<"a">>, <<"b">>, <<"new">>], follow}, rdwr, [create], O0),
    {{ok, 2, 0}, O2} = call(1, r(write, [W, 0, <<"hi">>]), O1),
    ?assertEqual({ok, <<"hi">>}, reply(1, r(read, [W, 0, 10]), O2)),
    {ok, A} = ?TREE:ino(Fs, [<<"a">>]),
    {ok, B} = ?TREE:ino(Fs, [<<"a">>, <<"b">>]),
    {ok, New} = ?TREE:ino(Fs, [<<"a">>, <<"b">>, <<"new">>]),
    ?assertEqual({1, 1, 1}, {?TREE:forgets(Fs, A), ?TREE:forgets(Fs, B), ?TREE:forgets(Fs, New)}),
    {ok, O3} = call(1, r(close, [W]), O2),
    ?assertEqual(1, ?TREE:forgets(Fs, New)),
    ?assertEqual(1, ?TREE:calls(Fs, clunk)),
    ?assertEqual(3, ?TREE:calls(Fs, forget)),
    ?assertMatch(#{opens := 0}, erx_fs_owner:info(O3)).

%% An open with no access holds its node through the tree's hold/2 for its life,
%% and the walk that reached it is forgotten at the end of its step: its close
%% clunks the hold once and forgets nothing.
an_open_with_no_access_holds_its_node_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    {N, O1} = open(1, {grant, 11, [<<"top">>], follow}, none, O0),
    {ok, Top} = ?TREE:ino(Fs, [<<"top">>]),
    ?assertEqual({1, 0}, {?TREE:calls(Fs, hold), ?TREE:clunks(Fs, {held, Top})}),
    ?assertEqual(1, ?TREE:forgets(Fs, Top)),
    {ok, O2} = call(1, r(close, [N]), O1),
    ?assertEqual({1, 1, 1}, {?TREE:clunks(Fs, {held, Top}), ?TREE:calls(Fs, clunk), ?TREE:forgets(Fs, Top)}),
    ?assertMatch(#{opens := 0}, erx_fs_owner:info(O2)).

%%% Records of the owner's own domain (docs/design-file-requests.md#crossings).

%% A local record: its reply and the watch effects before it.
local(Caller, Operation, Fields, O) ->
    Tag = make_ref(),
    {Effects, O1} = erx_fs_owner:local_record(Caller, list_to_tuple([Operation, Tag | Fields]), O),
    {Watch, [{send_once, Caller, Tag, Reply}]} = lists:split(length(Effects) - 1, Effects),
    {Watch, Reply, O1}.

caller() ->
    spawn(fun() -> receive stop -> ok end end).

%% A record of the owner's own domain takes no admission row: two callers
%% with more records each than file_records, none taken yet, are all
%% answered and none eagain.
local_callers_take_no_admission_test() ->
    {_, _, O0} = new([{31, own, rw, []}]),
    Callers = [caller(), caller()],
    Records = [{C, {getattr, make_ref(), {grant, 31, [<<"top">>], follow}}} || C <- Callers, _ <- lists:seq(1, 17)],
    {Effects, O1} = lists:foldl(fun({C, R}, {Acc, O}) ->
                                        {E, O2} = erx_fs_owner:local_record(C, R, O),
                                        {Acc ++ E, O2}
                                end, {[], O0}, Records),
    ?assertEqual(34, length([ok || {send_once, _, _, {ok, #{}}} <- Effects])),
    ?assertEqual(Effects, [E || {send_once, _, _, {ok, _}} = E <- Effects]),
    ?assertMatch(#{rows := 0, refused := 0}, erx_fs_owner:info(O1)).

%% A local caller holding nothing leaves nothing behind: the owner watches a
%% caller of its own domain only while the caller has opens, so callers that
%% come and go are not watched and leave no row.
a_local_caller_holding_nothing_leaves_no_row_test() ->
    {_, _, O0} = new([{31, own, rw, []}]),
    Top = {grant, 31, [<<"top">>], follow},
    O1 = lists:foldl(fun(_, O) -> {[], {ok, _}, O2} = local(caller(), getattr, [Top], O), O2 end,
                     O0, lists:seq(1, 10)),
    ?assertMatch(#{rows := 0}, erx_fs_owner:info(O1)),
    C = caller(),
    {[{monitor, C}], {ok, N, _}, O2} = local(C, open, [Top, read, [], 0], O1),
    {[{demonitor, C}], ok, O3} = local(C, close, [N], O2),
    ?assertMatch(#{rows := 0, opens := 0}, erx_fs_owner:info(O3)).

%% A local caller's tag names one record at a time: a second record under the
%% tag of one its keeper holds is refused eagain, and the kept one is
%% answered with its own check.
a_local_tag_in_use_is_refused_test() ->
    {_, _, O0} = new([{11, own, rw, []}]),
    Me = self(),
    {[{monitor, Me}], {ok, P, _}, O1} = local(Me, open, [{grant, 11, [<<"p">>], follow}, read, [], 0], O0),
    Tag = make_ref(),
    {[{wait, own, Tag, Me, _}], O2} = erx_fs_owner:local_record(Me, {read, Tag, P, 0, 10}, O1),
    ?assertEqual({[{send_once, Me, Tag, {error, eagain}}], O2},
                 erx_fs_owner:local_record(Me, {read, Tag, P, 0, 5}, O2)),
    Alias = make_ref(),
    O3 = erx_fs_owner:waiting(own, Tag, Alias, O2),
    ?assertMatch({[{send_once, Me, Tag, {ok, <<"0123456789">>}}], _},
                 erx_fs_owner:answered(Alias, {ok, <<"0123456789">>}, O3)).

%% Each route refuses the other's tag: another domain's record with a
%% reference would take no row past the sender's count, and a local record
%% with an entry would name a row of no domain.
a_tag_of_the_other_route_is_refused_test() ->
    {_, _, O0} = new([{11, 1, rw, []}, {31, own, rw, []}]),
    Ref = make_ref(),
    Me = self(),
    ?assertMatch({[{send_once, Me, Ref, {error, einval}}], _},
                 erx_fs_owner:record(1, Me, {getattr, Ref, {grant, 11, [], follow}}, O0)),
    ?assertMatch({[{send_once, Me, {work, 0, 0}, {error, einval}}], _},
                 erx_fs_owner:local_record(Me, r(getattr, [{grant, 31, [], follow}]), O0)),
    %% A local caller reaches no grant of another domain.
    ?assertMatch({[], {error, eacces}, _}, local(Me, getattr, [{grant, 11, [], follow}], O0)).

%% An open of the owner's own domain serves every process of the domain
%% (docs/design-file-requests.md#crossings): another caller uses and closes
%% it, the owner watches each opener from its first open to its last, and an
%% opener's end ends the opens it made and no other.
a_local_open_serves_its_whole_domain_test() ->
    {_, _, O0} = new([{31, own, rw, []}]),
    [A, B, C] = [caller(), caller(), caller()],
    Top = {grant, 31, [<<"top">>], follow},
    {[{monitor, A}], {ok, A1, _}, O1} = local(A, open, [Top, read, [], 0], O0),
    {[], {ok, A2, _}, O2} = local(A, open, [Top, write, [], 0], O1),
    {[{monitor, B}], {ok, B1, _}, O3} = local(B, open, [Top, read, [], 0], O2),
    ?assertMatch({[], {ok, <<"top">>}, _}, local(B, read, [A1, 0, 3], O3)),
    {[], ok, O4} = local(B, close, [A1], O3),
    ?assertMatch(#{opens := 2}, erx_fs_owner:info(O4)),
    {[{demonitor, A}], O5} = erx_fs_owner:caller_down(A, O4),
    ?assertMatch(#{opens := 1}, erx_fs_owner:info(O5)),
    ?assertMatch({[], {error, eio}, _}, local(B, read, [A2, 0, 3], O5)),
    ?assertMatch({[], {ok, <<"top">>}, _}, local(C, read, [B1, 0, 3], O5)),
    %% A close by another caller of an opener's last open ends its watch.
    {[{monitor, C}], {ok, C1, _}, O6} = local(C, open, [Top, read, [], 0], O5),
    {[{demonitor, C}], ok, O7} = local(B, close, [C1], O6),
    {[{demonitor, B}], ok, O8} = local(B, close, [B1], O7),
    ?assertMatch(#{opens := 0}, erx_fs_owner:info(O8)).

%% Taking back a grant of the owner's own domain ends its callers' opens
%% and their watches.
a_local_grants_revoke_ends_its_callers_opens_test() ->
    {_, _, O0} = new([{31, own, rw, []}]),
    A = caller(),
    {[{monitor, A}], {ok, _, _}, O1} = local(A, open, [{grant, 31, [<<"top">>], follow}, read, [], 0], O0),
    {Effects, O2} = erx_fs_owner:revoke(31, O1),
    ?assertEqual([{demonitor, A}], Effects),
    ?assertMatch(#{opens := 0, grants := 0}, erx_fs_owner:info(O2)).

%% A local caller with no opens whose read a keeper holds is watched while
%% the read is held: at its end the keeper is flushed, which answers a read not
%% begun eintr and takes nothing for it (a line meant for the next reader, such
%% as a pairing passkey, stays), and that answer goes to no one; and a held read
%% answered ends the watch with it.
a_local_callers_held_read_ends_with_it_test() ->
    {_, _, O0} = new([{11, own, rw, []}]),
    [B, A] = [caller(), caller()],
    {[{monitor, B}], {ok, P, _}, O1} = local(B, open, [{grant, 11, [<<"p">>], follow}, read, [], 0], O0),
    Tag = make_ref(),
    {[{monitor, A}, {wait, own, Tag, Keeper, _}], O2} =
        erx_fs_owner:local_record(A, {read, Tag, P, 0, 10}, O1),
    Alias = make_ref(),
    {Ended, O3} = erx_fs_owner:caller_down(A, erx_fs_owner:waiting(own, Tag, Alias, O2)),
    ?assertEqual([{flush, Keeper, Alias}], Ended -- [{demonitor, A}]),
    ?assertMatch(#{rows := 1, opens := 1}, erx_fs_owner:info(O3)),
    {[], O3a} = erx_fs_owner:answered(Alias, {error, eintr}, O3),
    ?assertMatch(#{rows := 0, opens := 1}, erx_fs_owner:info(O3a)),
    Tag2 = make_ref(),
    {[{monitor, A}, {wait, own, Tag2, Keeper, _}], O4} =
        erx_fs_owner:local_record(A, {read, Tag2, P, 0, 10}, O3a),
    Alias2 = make_ref(),
    ?assertMatch({[{demonitor, A}, {send_once, A, Tag2, {ok, <<"line">>}}], _},
                 erx_fs_owner:answered(Alias2, {ok, <<"line">>}, erx_fs_owner:waiting(own, Tag2, Alias2, O4))).

%% A close waits for the records a keeper holds on its open: the keeper is
%% flushed and the open takes no more records; the keeper's answer is the read's
%% reply, and only then is the open's handle clunked and the close answered. For
%% the own domain the reader, which made no open, is watched until then.
a_close_waits_for_the_reads_held_on_its_open_test() ->
    {_, _, O0} = new([{11, 1, rw, []}, {31, own, rw, []}]),
    Me = self(),
    {P, O1} = open(1, {grant, 11, [<<"p">>], follow}, read, O0),
    Read = w(read, 1, [P, 0, 10]),
    Tag = element(2, Read),
    {[{wait, 1, Tag, Keeper, _}], O2} = erx_fs_owner:record(1, Me, Read, O1),
    Alias = make_ref(),
    Close = r(close, 2, [P]),
    {Closed, O3} = erx_fs_owner:record(1, Me, Close, erx_fs_owner:waiting(1, Tag, Alias, O2)),
    ?assertEqual([{flush, Keeper, Alias}], Closed),
    ?assertEqual({error, eio}, reply(1, r(read, 3, [P, 0, 10]), O3)),
    ?assertMatch(#{opens := 1}, erx_fs_owner:info(O3)),
    {Answered, O3a} = erx_fs_owner:answered(Alias, {ok, <<"x">>}, O3),
    ?assertEqual([{send, 1, [{Me, Tag, {ok, <<"x">>}}, {Me, element(2, Close), ok}]}], Answered),
    O4 = erx_fs_owner:sent(1, 2, O3a),
    ?assertMatch(#{rows := 0, opens := 0}, erx_fs_owner:info(O4)),
    [B, A] = [caller(), caller()],
    {[{monitor, B}], {ok, Q, _}, O5} = local(B, open, [{grant, 31, [<<"p">>], follow}, read, [], 0], O4),
    LTag = make_ref(),
    {[{monitor, A}, {wait, own, LTag, Keeper, _}], O6} =
        erx_fs_owner:local_record(A, {read, LTag, Q, 0, 10}, O5),
    LAlias = make_ref(),
    O7 = erx_fs_owner:waiting(own, LTag, LAlias, O6),
    CTag = make_ref(),
    {LClosed, O8} = erx_fs_owner:local_record(B, {close, CTag, Q}, O7),
    ?assertEqual([{flush, Keeper, LAlias}], LClosed),
    {LAnswered, O9} = erx_fs_owner:answered(LAlias, {error, eintr}, O8),
    ?assertEqual(lists:sort([{demonitor, A}, {demonitor, B},
                             {send_once, A, LTag, {error, eintr}}, {send_once, B, CTag, ok}]),
                 lists:sort(LAnswered)),
    ?assertMatch(#{rows := 0, opens := 0}, erx_fs_owner:info(O9)).

%% Design, Tests: "Qids in replies", the owner half: an open answers the qid of
%% each node its walk reached, in order, or its start's for no names; a stopped
%% walk the qids of the names it walked and, at a link, the link's; mkdir and
%% symlink the made node's; getattr its node's, with data_version and its bit.
qids_in_replies_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    Abf = [<<"a">>, <<"b">>, <<"f">>],
    ?assertMatch({ok, _, [_, _, _]}, reply(1, r(open, [{grant, 11, Abf, follow}, read, [], 0]), O0)),
    {{ok, N, Qids}, O1} = call(1, r(open, [{grant, 11, Abf, follow}, none, [], 0]), O0),
    ?assertEqual(?TREE:qids(Fs, Abf), Qids),
    ?assertEqual({ok, N + 1, [lists:last(Qids)]}, reply(1, r(open, [{open, N, [], follow}, none, [], 0]), O1)),
    {ok, Root} = ?TREE:ino(Fs, []),
    ?assertMatch({ok, _, [{128, _, Root}]}, reply(1, r(open, [{grant, 11, [], follow}, read, [directory], 0]), O1)),
    ?assertEqual({walked, place, 2, enoent, ?TREE:qids(Fs, [<<"a">>, <<"b">>])},
                 reply(1, r(getattr, [{grant, 11, [<<"a">>, <<"b">>, <<"x">>], follow}]), O1)),
    {{ok, QK}, O2} = call(1, r(symlink, [{grant, 11, [<<"a">>], follow}, <<"k">>, <<"b">>]), O1),
    ?assertEqual(?TREE:qids(Fs, [<<"a">>, <<"k">>]), [hd(?TREE:qids(Fs, [<<"a">>])), QK]),
    ?assertMatch({2, _, _}, QK),
    ?assertEqual({walked, place, 1, link, ?TREE:qids(Fs, [<<"a">>, <<"k">>])},
                 reply(1, r(getattr, [{grant, 11, [<<"a">>, <<"k">>, <<"f">>], follow}]), O2)),
    {{ok, QD}, O3} = call(1, r(mkdir, [{grant, 11, [<<"a">>], follow}, <<"d">>, 8#755, false]), O2),
    ?assertEqual(lists:last(?TREE:qids(Fs, [<<"a">>, <<"d">>])), QD),
    {ok, #{qid := QF, data_version := Version, valid := Valid}} = reply(1, r(getattr, [{grant, 11, Abf, follow}]), O3),
    ?assertEqual(lists:last(?TREE:qids(Fs, Abf)), QF),
    ?assertEqual(element(3, QF) * 10, Version),
    ?assert(lists:member(data_version, Valid)).

%% Design, Tests: "A read reaches a keeper's file on a work entry": its tree
%% answers a wait, the owner gives the keeper nothing and answers held; sent
%% again on a wait entry, the keeper is handed it.
a_held_read_on_a_work_entry_is_answered_held_test() ->
    {_, _, O0} = new([{11, 1, rw, []}]),
    {P, O1} = open(1, {grant, 11, [<<"p">>], follow}, read, O0),
    Me = self(),
    Work = r(read, 3, [P, 0, 10]),
    ?assertMatch({[{send, 1, [{Me, {work, 3, 0}, held}]}], _}, erx_fs_owner:record(1, Me, Work, O1)),
    Write = r(write, 4, [P, 0, <<"x">>]),
    {_, O2} = erx_fs_owner:record(1, Me, Work, O1),
    ?assertMatch(#{rows := 1}, erx_fs_owner:info(O2)),
    ?assertNotMatch({[{wait, _, _, _, _} | _], _}, erx_fs_owner:record(1, Me, Write, O2)),
    Wait = w(read, 3, [P, 0, 10]),
    ?assertMatch({[{wait, 1, {wait, 3, 0}, Me, {read, _, 10}}], _},
                 erx_fs_owner:record(1, Me, Wait, erx_fs_owner:sent(1, 1, O2))).

%% Design, Tests: "A caller flushes a read a keeper holds": a cancel of the
%% record's tag flushes its keeper, whose answer, eintr, is the read's reply;
%% a cancel of another generation, or of a record that holds no keeper, does
%% nothing; an own-domain caller cancels by its reference.
a_cancel_flushes_the_keeper_of_a_held_read_test() ->
    {_, _, O0} = new([{11, 1, rw, []}, {31, own, rw, []}]),
    {P, O1} = open(1, {grant, 11, [<<"p">>], follow}, read, O0),
    Me = self(),
    Read = w(read, 2, [P, 0, 10]),
    Tag = element(2, Read),
    {[{wait, 1, Tag, Keeper, _}], O2} = erx_fs_owner:record(1, Me, Read, O1),
    Alias = make_ref(),
    O3 = erx_fs_owner:waiting(1, Tag, Alias, O2),
    ?assertEqual({[], O3}, erx_fs_owner:record(1, Me, {cancel, {wait, 2, 1}}, O3)),
    ?assertEqual({[], O3}, erx_fs_owner:record(1, Me, {cancel, {wait, 5, 0}}, O3)),
    ?assertEqual({[{flush, Keeper, Alias}], O3}, erx_fs_owner:record(1, Me, {cancel, Tag}, O3)),
    ?assertMatch({[{send, 1, [{Me, Tag, {error, eintr}}]}], _}, erx_fs_owner:answered(Alias, {error, eintr}, O3)),
    {[{monitor, _}], {ok, Q, _}, O4} = local(Me, open, [{grant, 31, [<<"p">>], follow}, read, [], 0], O3),
    LTag = make_ref(),
    {_, O5} = erx_fs_owner:local_record(Me, {read, LTag, Q, 0, 10}, O4),
    LAlias = make_ref(),
    O6 = erx_fs_owner:waiting(own, LTag, LAlias, O5),
    ?assertMatch({[{flush, Keeper, LAlias}], _}, erx_fs_owner:local_record(Me, {cancel, LTag}, O6)).

%% Design, Tests: "A walk to a link", the owner half: an open with no access
%% whose last name is a link, in a place that does not follow it, opens the
%% link; readlink and getattr answer from it where their place does not
%% follow it and eloop where it does, an open with an access mode from it is
%% eloop where its place follows and emlink where it does not, and remove
%% removes the link and not its target.
an_open_with_no_access_opens_a_final_link_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    ?assertEqual({walked, place, 0, link, ?TREE:qids(Fs, [<<"l">>])},
                 reply(1, r(open, [{grant, 11, [<<"l">>], follow}, none, [], 0]), O0)),
    {{ok, L, [QL]}, O1} = call(1, r(open, [{grant, 11, [<<"l">>], nofollow}, none, [], 0]), O0),
    ?assertEqual(?TREE:qids(Fs, [<<"l">>]), [QL]),
    ?assertEqual({ok, <<"a">>}, reply(1, r(readlink, [{open, L, [], nofollow}]), O1)),
    ?assertMatch({ok, #{qid := {2, _, _}}}, reply(1, r(getattr, [{open, L, [], nofollow}]), O1)),
    ?assertEqual({error, eloop}, reply(1, r(getattr, [{open, L, [], follow}]), O1)),
    ?assertEqual({error, eloop}, reply(1, r(open, [{open, L, [], follow}, read, [], 0]), O1)),
    ?assertEqual({error, emlink}, reply(1, r(open, [{open, L, [], nofollow}, read, [], 0]), O1)),
    ?assertMatch({ok, _, [QL]}, reply(1, r(open, [{open, L, [], nofollow}, none, [], 0]), O1)),
    {ok, O2} = call(1, r(remove, [L]), O1),
    ?assertEqual(none, ?TREE:ino(Fs, [<<"l">>])),
    ?assertMatch({ok, _}, ?TREE:ino(Fs, [<<"a">>])),
    ?assertMatch(#{opens := 0}, erx_fs_owner:info(O2)).

%% An owner takes the owner's form alone: a path, a record without the members only
%% the owner's form has, a caller's own record and a value only a caller may write are
%% refused einval, from the own domain and from another, before any callback.
a_record_of_the_callers_form_is_refused_test() ->
    {Fs, _, O0} = new([{11, 1, rw, []}]),
    Walks = ?TREE:calls(Fs, walk),
    Callers = [{getattr, [{cwd, <<"a">>, follow}]},
               {getattr, [{at, 9, <<"a/b">>, nofollow}]},
               {mkdir, [{grant, 11, [], follow}, 8#755, false]},
               {lock, [9, wrlck, 0, 0, false]},
               {read, [9, here, 1]},
               {setattr, [{grant, 11, [<<"a">>], follow}, #{atime => {0, now}}]},
               {seek, [9, 0, bof]},
               {chdir, [{grant, 11, [<<"a">>], follow}]}],
    Me = self(),
    [begin
         ?assertEqual({error, einval}, element(2, local(Me, Op, Fields, O0)), {Op, Fields}),
         ?assertEqual({error, einval}, reply(1, r(Op, Fields), O0), {Op, Fields})
     end || {Op, Fields} <- Callers],
    ?assertEqual(Walks, ?TREE:calls(Fs, walk)),
    ?assertMatch(#{opens := 0, rows := 0}, erx_fs_owner:info(O0)).
