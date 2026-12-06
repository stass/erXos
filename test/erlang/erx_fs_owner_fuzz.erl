%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Random sequences of steps through erx_fs_owner, the pure core of a tree's owner
%% (docs/design-file-requests.md, "Trees"), over erx_fs_owner_test_tree: records from
%% the owner's own domain and from client domains, valid ones on the tree's names and
%% the opens they made, ones with a field replaced by an arbitrary term, ones on a pool
%% entry past the grammar's bound or still held, ones naming another domain's grant or
%% no grant; and the shell's events: a connection that takes only some replies and its
%% ready notice, the answers of the keeper that holds a read of the pipe, valid, of
%% another record's shape or arbitrary, its end, a caller's end, a domain's end and a
%% revoke. Domain 3 holds no grant. A shell here performs the core's effects as erx_fs
%% does, with references of its own in place of monitors.
%%
%% Whatever arrives, the core never raises, and:
%% * a reply goes only to a record its domain sent and still awaits, under that record's
%%   tag, and erx_file_grammar:decode_reply/2 accepts it for that record; a refusal with
%%   no row is an error;
%% * a record that names a grant of another domain, or no grant, is answered an error;
%% * a flush goes only to the keeper of a record the core handed it and has not settled.
%%
%% The seed comes from make check-fuzz. tools/fuzz/erx_fs_owner.rb also seeds faults in
%% copies of erx_fs_owner that a check must catch.
-module(erx_fs_owner_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(TREE, erx_fs_owner_test_tree).
-define(SEQUENCES, 3000).
-define(STEPS, 80).
-define(REMOTE, [1, 2, 3]).
-define(NAMES, [<<"p">>, <<"p">>, <<"p">>, <<"a">>, <<"b">>, <<"f">>, <<"top">>, <<"p">>, <<"l">>, <<"sub">>, <<"s">>, <<"n">>,
                <<"..">>, <<"a/b">>, <<>>]).

%% The shell a core of these cases is run by, which stands for the owner's process: a
%% process other than the test, which erx_fs_owner_test_tree's pipe names its keeper.
shell() -> spawn(fun() -> ok end).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    lists:foreach(fun(_) -> sequence() end, lists:seq(1, ?SEQUENCES)),
    io:format("fuzz: ~b sequences ok~n", [?SEQUENCES]).

%% One sequence: an owner with grants 11 and 12 for its own domain, 21 for domain 1
%% (read-only) and 22 for domain 2, all on one tree.
sequence() ->
    {Tab, _} = Fs = ?TREE:new(),
    Grants = #{11 => own, 12 => own, 21 => 1, 22 => 2},
    Owner = maps:fold(fun(No, Domain, O) ->
                              {ok, Ino} = ?TREE:ino(Fs, []),
                              Rights = case No of 21 -> ro; _ -> rw end,
                              {{ok, _, _}, O1} = erx_fs_owner:grant(No, Domain, {ok, {Tab, Ino}}, Rights, O),
                              O1
                      end, erx_fs_owner:new(?TREE, shell()), Grants),
    Callers = [spawn(fun() -> receive stop -> ok end end) || _ <- [1, 2]],
    State = #{owner => Owner, grants => Grants, awaiting => #{}, waits => #{}, opens => [0, 1],
              callers => Callers, dup => none},
    try
        lists:foldl(fun(_, S) -> step(S) end, State, lists:seq(1, ?STEPS))
    after
        [exit(C, kill) || C <- Callers],
        ets:delete(Tab)
    end.

%% Steps -------------------------------------------------------------------

step(S) ->
    case rand:uniform(20) of
        N when N =< 8 -> remote(S);
        N when N =< 14 -> local(S);
        15 -> answer(S);
        16 -> keeper_down(S);
        17 -> caller_down(S);
        18 -> core(S, fun(O) -> erx_fs_owner:lane_ready(pick(?REMOTE), O) end);
        19 -> domain_down(S);
        20 -> revoke(S)
    end.

%% A record from a client domain on an entry of its sender's pools, the entry past the
%% grammar's bound now and then.
remote(S) ->
    Domain = pick(?REMOTE),
    Tag = {pick([work, wait]), rand:uniform(?ERX_FILE_RECORDS + 2) - 1, rand:uniform(3) - 1},
    sent(S, Domain, domain_pid(Domain), Tag, fun(Term, O) -> erx_fs_owner:record(Domain, domain_pid(Domain), Term, O) end).

%% A record from a caller of the owner's own domain, its tag now and then one it already
%% has in flight.
local(#{awaiting := Awaiting, callers := Callers} = S) ->
    Caller = pick(Callers),
    Roll = rand:uniform(8),
    Tag = case [T || {own, T} := _ <- Awaiting] of
              [_ | _] = InFlight when Roll =:= 1 -> pick(InFlight);
              _ -> make_ref()
          end,
    sent(S, own, Caller, Tag, fun(Term, O) -> erx_fs_owner:local_record(Caller, Term, O) end).

sent(#{awaiting := Awaiting, grants := Grants} = S, Domain, From, Tag, Send) ->
    Term = erlang:insert_element(2, record(S), Tag),
    Key = {Domain, key(Tag)},
    S1 = case is_map_key(Key, Awaiting) of
             true -> S#{dup => Key};
             false -> S#{awaiting => Awaiting#{Key => {Tag, From, Term, foreign(Domain, Term, Grants)}}, dup => none}
         end,
    core(S1, fun(O) -> Send(Term, O) end).

%% The keeper's answer to a read it holds, or to an alias it never held.
answer(#{waits := Waits} = S) ->
    Alias = case maps:keys(Waits) of
                [] -> make_ref();
                Keys -> pick([make_ref() | Keys])
            end,
    Result = pick([{ok, <<"line">>}, {ok, binary:copy(<<1>>, 40)}, {ok, 1, 0}, {error, eio}, {error, not_an_errno},
                   arbitrary(), {ok, <<>>}]),
    core(S#{waits := maps:remove(Alias, Waits)}, fun(O) -> erx_fs_owner:answered(Alias, Result, O) end).

keeper_down(#{waits := Waits} = S) ->
    case maps:keys(Waits) of
        [] -> S;
        Keys ->
            Alias = pick(Keys),
            core(S#{waits := maps:remove(Alias, Waits)}, fun(O) -> erx_fs_owner:keeper_down(Alias, O) end)
    end.

%% A client domain's end: its records go unanswered, so it awaits none.
domain_down(S) ->
    Domain = pick(?REMOTE),
    #{awaiting := Awaiting, waits := Waits} = S1 = core(S, fun(O) -> erx_fs_owner:domain_down(Domain, O) end),
    S1#{awaiting := maps:filter(fun({D, _}, _) -> D =/= Domain end, Awaiting),
        waits := maps:filter(fun(_, {D, _}) -> D =/= Domain end, Waits)}.

%% A caller's end: its records a keeper holds go unanswered, so it awaits none.
caller_down(#{callers := Callers} = S) ->
    Caller = pick(Callers),
    #{awaiting := Awaiting} = S1 = core(S, fun(O) -> erx_fs_owner:caller_down(Caller, O) end),
    S1#{awaiting := maps:filter(fun(_, {_, From, _, _}) -> From =/= Caller end, Awaiting)}.

%% A grant taken back, or a number no grant has: its number names no grant from then on.
revoke(#{grants := Grants} = S) ->
    No = pick([99 | maps:keys(Grants)]),
    core(S#{grants := maps:remove(No, Grants)}, fun(O) -> erx_fs_owner:revoke(No, O) end).

%% One step of the core, its effects performed and checked.
core(#{owner := Owner} = S, Step) ->
    {Effects, Owner1} = try Step(Owner)
                        catch Class:Reason:Stack -> fail({raised, Class, Reason, Stack})
                        end,
    lists:foldl(fun effect/2, S#{owner := Owner1}, Effects).

%% Effects -------------------------------------------------------------------

%% The connection takes some of the replies, now and then none, and the rest stay rows
%% until lane_ready/2 sends them again.
effect({send, Domain, Replies}, #{owner := O} = S) ->
    Taken = case rand:uniform(4) of 1 -> rand:uniform(length(Replies) + 1) - 1; _ -> length(Replies) end,
    {Took, _} = lists:split(Taken, Replies),
    S1 = lists:foldl(fun({From, Tag, Reply}, Acc) -> replied(Domain, From, Tag, Reply, Acc) end, S, Took),
    S1#{owner := erx_fs_owner:sent(Domain, Taken, O)};
effect({send_once, From, Tag, Reply}, #{dup := Dup, awaiting := Awaiting} = S) ->
    Domain = domain_of(From, S),
    Key = {Domain, key(Tag)},
    case Awaiting of
        _ when Key =:= Dup ->
            is_error(Reply) orelse fail({record_on_a_held_tag_answered, Tag, Reply}),
            S;
        #{Key := {Tag, From, _, _}} when Domain =:= own ->
            replied(own, From, Tag, Reply, S);
        #{Key := {Tag, _, _, _}} ->
            is_error(Reply) orelse fail({row_less_reply_not_an_error, Tag, Reply}),
            S#{awaiting := maps:remove(Key, Awaiting)};
        #{} ->
            fail({reply_to_no_awaited_record, Domain, Tag, Reply})
    end;
effect({wait, Domain, Tag, _Keeper, _Request}, #{owner := O, waits := Waits} = S) ->
    Alias = make_ref(),
    S#{owner := erx_fs_owner:waiting(Domain, Tag, Alias, O), waits := Waits#{Alias => {Domain, key(Tag)}}};
effect({flush, _Keeper, Alias}, #{waits := Waits} = S) ->
    is_map_key(Alias, Waits) orelse fail({flush_of_no_held_record, Alias}),
    S#{waits := maps:remove(Alias, Waits)};
effect({monitor, _}, S) ->
    S;
effect({demonitor, _}, S) ->
    S;
effect(Other, _S) ->
    fail({unknown_effect, Other}).

%% A reply on a row: to a record its domain awaits, under its tag, in its shapes, and an
%% error for a record that names another domain's grant.
replied(Domain, From, Tag, Reply, #{awaiting := Awaiting} = S) ->
    Key = {Domain, key(Tag)},
    case Awaiting of
        #{Key := {Tag, From, Term, Foreign}} ->
            check_shape(Term, Reply),
            Foreign andalso not is_error(Reply) andalso fail({another_domains_grant_served, Domain, Term, Reply}),
            opened(Term, Reply, S#{awaiting := maps:remove(Key, Awaiting)});
        #{} ->
            fail({reply_to_no_awaited_record, Domain, Tag, Reply})
    end.

check_shape(Term, Reply) ->
    case erx_file_grammar:decode(Term) of
        {ok, Record} ->
            case erx_file_grammar:decode_reply(Record, Reply) of
                {ok, _} -> ok;
                _ -> is_error(Reply) orelse fail({reply_outside_its_shapes, Term, Reply})
            end;
        _ ->
            is_error(Reply) orelse fail({refused_record_answered, Term, Reply})
    end.

%% Whether Term names a grant that is not Domain's when it is sent: such a record is
%% answered an error, whatever comes after.
foreign(Domain, Term, Grants) ->
    lists:any(fun({grant, No, _}) -> maps:get(No, Grants, none) =/= Domain; (_) -> false end, tuple_to_list(Term)).

%% An open's number joins the opens later records use, the latest eight.
opened(Term, {ok, N}, #{opens := Opens} = S) when element(1, Term) =:= open, is_integer(N) ->
    S#{opens := lists:sublist([N | Opens], 8)};
opened(_, _, S) ->
    S.

is_error({error, Errno}) -> is_atom(Errno);
is_error(_) -> false.

fail(What) ->
    erlang:error({check_failed, What}).

%% Records -------------------------------------------------------------------

%% A record without its tag: one of the grammar's on the tree's names, the opens the
%% sequence uses and its grants, with a field replaced by an arbitrary term now and then.
record(#{opens := Opens, grants := Grants}) ->
    Place = fun() -> place(Opens, Grants) end,
    Open = pick(Opens),
    Record = case rand:uniform(12) of
                 1 -> {open, Place(), pick([read, write, rdwr, none]), flags(), 8#644};
                 2 -> {close, Open};
                 3 -> {read, Open, rand:uniform(8) - 1, rand:uniform(16)};
                 4 -> {write, Open, rand:uniform(8) - 1, pick([<<"x">>, <<"data">>])};
                 5 -> {getattr, Place()};
                 6 -> {setattr, Place(), pick([#{mode => 8#600}, #{size => 0}, #{mtime => {1, 2}}])};
                 7 -> {readdir, Open, 0, pick([0, 30, 4096])};
                 8 -> {mkdir, Place(), name(), 8#755};
                 9 -> {unlink, Place(), name(), pick([true, false])};
                 10 -> {rename, Place(), name(), Place(), name()};
                 11 -> {remove, Open};
                 12 -> {statfs, Place()}
             end,
    case rand:uniform(10) of
        1 -> setelement(rand:uniform(tuple_size(Record)), Record, arbitrary());
        _ -> Record
    end.

place(Opens, Grants) ->
    Names = [name() || _ <- lists:seq(1, rand:uniform(3) - 1)],
    case rand:uniform(3) of
        1 -> {open, pick(Opens), Names};
        _ -> {grant, pick([11, 12, 21, 22, 99 | maps:keys(Grants)]), Names}
    end.

flags() ->
    [F || F <- [create, excl, trunc, append, directory, nofollow], rand:uniform(4) =:= 1].

name() -> pick(?NAMES).

arbitrary() ->
    pick([foo, -1, 16#100000000, <<0>>, [], {}, {grant}, #{}, make_ref(), 3.5, [a | b]]).

%% Helpers -------------------------------------------------------------------

pick(List) -> lists:nth(rand:uniform(length(List)), List).

key({Pool, Entry, _}) -> {Pool, Entry};
key(Tag) -> Tag.

domain_of(From, #{callers := Callers}) ->
    case lists:member(From, Callers) of
        true -> own;
        false -> hd([D || D <- ?REMOTE, domain_pid(D) =:= From])
    end.

%% A pid of domain D's node, as erx_dist's stand-in reads D from it.
domain_pid(D) ->
    binary_to_term(<<131, 88, 119, 9, "d@erxos11", 1:32, 0:32, D:32>>).
