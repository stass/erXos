%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Random sequences of steps through erx_fs_owner, the pure core of a tree's owner
%% (docs/design-file-requests.md, "Trees"), over erx_fs_owner_test_tree: records from
%% the owner's own domain and from client domains, valid ones on the tree's names and
%% the opens they made, mostly the sender's own opens and grants and mostly of the pipe
%% `p` and the files `top` and `a/f`; ones with a field replaced by an arbitrary term,
%% ones of the wrong arity, terms that are no record, a reference tag from a client
%% domain and a pool entry from the owner's own; ones on a pool entry past the
%% grammar's bound or still held, ones naming another domain's grant or open, or no
%% grant; ones naming another domain's sender as the one their replies go to; and the
%% shell's events: a connection that takes only some replies and its
%% ready notice, the answers of the keeper that holds a read or a write of the pipe,
%% valid, of another record's shape or arbitrary, its end, a caller's end, a domain's
%% end and a revoke, each grant taken away given back under a new number. Domain 3
%% holds no grant until one is given back to it. A shell here performs the core's
%% effects as erx_fs does, with references of its own in place of monitors.
%%
%% Ahead of the sequences, one fixed case (another_domains_open/0) reads an open only another
%% domain was given, so the check of whose open served a record meets that record on every
%% run rather than when a sequence happens to send it.
%%
%% Whatever arrives, the core never raises, and:
%% * a record whose sender is of another domain than the one it came from is answered to
%%   no one;
%% * a reply goes only to a record its domain sent and still awaits, under that record's
%%   tag, and erx_file_grammar:decode_reply/2 accepts it for that record; a refusal with
%%   no row is an error;
%% * a record that names a grant of another domain, or no grant, or an open only another
%%   domain was ever given, is answered an error;
%% * a flush goes only to the keeper of a record the core handed it and has not settled.
%%
%% Each check fails with its own name, the verdict a seeded fault expects. The seed comes
%% from make check-fuzz. tools/fuzz/erx_fs_owner.rb also seeds faults in copies of
%% erx_fs_owner that a check must catch.
-module(erx_fs_owner_fuzz).

-export([run/1]).

-include("generated/erx_abi.hrl").

-define(TREE, erx_fs_owner_test_tree).
-define(SEQUENCES, 3000).
-define(STEPS, 80).
-define(REMOTE, [1, 2, 3]).
-define(DOMAINS, [own | ?REMOTE]).
-define(NAMES, [<<"p">>, <<"p">>, <<"p">>, <<"a">>, <<"b">>, <<"f">>, <<"top">>, <<"p">>, <<"l">>, <<"sub">>, <<"s">>, <<"n">>,
                <<"..">>, <<"a/b">>, <<>>]).

%% A record the shell sent and awaits a reply to: its tag, its sender, the term sent, and
%% whether it names another domain's grant or open, so that only an error answers it.
-record(awaited, {tag :: term(), from :: pid(), term :: term(), foreign :: boolean()}).

%% The shell a core of these cases is run by, which stands for the owner's process: a
%% process other than the test, which erx_fs_owner_test_tree's pipe names its keeper.
shell() -> spawn(fun() -> ok end).

run([Seed]) ->
    another_domains_open(),
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Reached = lists:foldl(fun(_, Acc) -> maps:merge_with(fun(_, A, B) -> A + B end, Acc, sequence()) end,
                          #{}, lists:seq(1, ?SEQUENCES)),
    io:format("fuzz: reached ~0p~n", [Reached]),
    io:format("fuzz: ~b sequences ok~n", [?SEQUENCES]).

%% One sequence, answering how many reads and writes it had served and records it had
%% handed a keeper.
sequence() ->
    with_owner(fun(State) -> maps:get(reached, lists:foldl(fun(_, S) -> step(S) end, State, lists:seq(1, ?STEPS))) end).

%% The fixed case of an open named across domains, which a random sequence reaches
%% only now and then: domain 1 opens top, and domain 2, which asked for no open, reads
%% the number domain 1 was given. Every reply is taken, so the read's is checked.
another_domains_open() ->
    with_owner(fun(S0) ->
                       S1 = sent(S0#{take := all}, 1, domain_pid(1), {open, {work, 0, 0}, {grant, 21, [<<"top">>], follow}, read, [], 8#644},
                                 fun(Term, O) -> erx_fs_owner:record(1, domain_pid(1), Term, O) end),
                       N = case maps:keys(maps:get(1, maps:get(opened, S1))) of
                               [Opened] -> Opened;
                               None -> fail(fixed_open_failed, None)
                           end,
                       sent(S1, 2, domain_pid(2), {read, {work, 0, 0}, N, 0, 4},
                            fun(Term, O) -> erx_fs_owner:record(2, domain_pid(2), Term, O) end)
               end).

%% Fun applied to a fresh owner and its shell's state, then both ended: an owner with
%% grants 11 and 12 for its own domain, 21 for domain 1 (read-only, as every grant of
%% domain 1 is) and 22 for domain 2, all on one tree.
with_owner(Fun) ->
    {Tab, Root} = ?TREE:new(),
    Callers = [spawn(fun() -> receive stop -> ok end end) || _ <- [1, 2]],
    Empty = #{owner => erx_fs_owner:new(?TREE, shell()), tab => Tab, root => Root, grants => #{}, next_no => 100,
              awaiting => #{}, waits => #{}, opens => maps:from_keys(?DOMAINS, [0, 1]),
              opened => maps:from_keys(?DOMAINS, #{}), asked => maps:from_keys(?DOMAINS, 0),
              callers => Callers, dup => none, dups => #{}, take => some,
              reached => #{read => 0, write => 0, wait => 0}},
    State = lists:foldl(fun({No, Domain}, S) -> give(No, Domain, S) end, Empty,
                        [{11, own}, {12, own}, {21, 1}, {22, 2}]),
    try
        Fun(State)
    after
        [exit(C, kill) || C <- Callers],
        ets:delete(Tab)
    end.

%% A grant numbered No of the tree's root for Domain.
give(No, Domain, #{owner := O, tab := Tab, root := Root, grants := Grants} = S) ->
    Rights = case Domain of 1 -> ro; _ -> rw end,
    {{ok, _, _}, O1} = erx_fs_owner:grant(No, Domain, {ok, {Tab, Root}}, Rights, O),
    S#{owner := O1, grants := Grants#{No => Domain}}.

%% A grant for Domain under the sequence's next number.
give_back(Domain, #{next_no := No} = S) ->
    give(No, Domain, S#{next_no := No + 1}).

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
%% grammar's bound now and then, and now and then a reference tag, which only the
%% owner's own domain uses. A record on an entry the domain awaits takes another
%% generation than the awaited one, so a reply under its tag is told from the held
%% record's.
remote(S) ->
    case rand:uniform(16) of
        1 -> misdirected(S);
        _ -> remote(pick(?REMOTE), S)
    end.

remote(Domain, #{awaiting := Awaiting} = S) ->
    Tag = case rand:uniform(12) of
              1 -> make_ref();
              _ -> fresh(Domain, {pick([work, wait]), rand:uniform(?ERX_FILE_RECORDS + 2) - 1, rand:uniform(3) - 1},
                         Awaiting)
          end,
    sent(S, Domain, domain_pid(Domain), random_record(S, Domain, Tag),
         fun(Term, O) -> erx_fs_owner:record(Domain, domain_pid(Domain), Term, O) end).

%% A record from a client domain that names another domain's sender as the one its
%% replies go to, as a domain whose runtime writes any pid it likes can: nothing goes to
%% anyone, so its reply cannot be taken as the other domain's on that entry (F1).
misdirected(#{owner := O, callers := Callers} = S) ->
    Domain = pick(?REMOTE),
    %% Another client domain's sender, or a process of the owner's own domain.
    Other = pick([domain_pid(pick(?REMOTE -- [Domain])), self() | Callers]),
    Term = random_record(S, Domain, {pick([work, wait]), rand:uniform(?ERX_FILE_RECORDS) - 1, 0}),
    case try erx_fs_owner:record(Domain, Other, Term, O)
         catch Class:Reason:Stack -> fail(raised, {Class, Reason, Stack})
         end of
        {[], O1} -> S#{owner := O1};
        {Effects, _} -> fail(reply_to_another_domains_sender, {Domain, Other, Term, Effects})
    end.

%% A record from a caller of the owner's own domain, its tag now and then one it already
%% has in flight, and now and then a pool entry, which only another domain uses.
local(#{awaiting := Awaiting, callers := Callers} = S) ->
    Caller = pick(Callers),
    Tag = case {rand:uniform(12), [T || {own, _} := #awaited{tag = T} <- Awaiting, is_reference(T)]} of
              {1, [_ | _] = InFlight} -> pick(InFlight);
              {2, _} -> {work, 0, 0};
              _ -> make_ref()
          end,
    sent(S, own, Caller, random_record(S, own, Tag), fun(Term, O) -> erx_fs_owner:local_record(Caller, Term, O) end).

fresh(Domain, {Pool, Index, Gen} = Tag, Awaiting) ->
    case Awaiting of
        #{{Domain, {Pool, Index}} := #awaited{tag = Tag}} -> {Pool, Index, Gen + 1};
        #{} -> Tag
    end.

%% A random record from Domain under Tag, now and then misshapen.
random_record(S, Domain, Tag) ->
    shaped(erlang:insert_element(2, record(S, Domain), Tag)).

%% Sends a record and checks the effects. A record on an entry Domain awaits is a
%% duplicate, which the core refuses at once: `dup`, its key, lasts for the effects
%% of its own send, where the refusal comes, and `dups`, its tag, until a record
%% with that tag is admitted again, so a row's reply under it is the duplicate's.
%% `asked` counts the opens each domain asked for (foreign/3).
sent(#{awaiting := Awaiting, asked := Asked, dups := Dups} = S0, Domain, From, Term, Send) ->
    S = S0#{asked := Asked#{Domain := maps:get(Domain, Asked) + asks_open(Term)}},
    Key = {Domain, key(tag_of(Term))},
    Sent = {Domain, tag_of(Term)},
    S1 = case Awaiting of
             #{Key := _} ->
                 S#{dup => Key, dups := Dups#{Sent => true}};
             #{} ->
                 S#{awaiting => Awaiting#{Key => #awaited{tag = tag_of(Term), from = From, term = Term,
                                                          foreign = foreign(Domain, Term, S)}},
                    dups := maps:remove(Sent, Dups)}
         end,
    (core(S1, fun(O) -> Send(Term, O) end))#{dup := none}.

%% A record now and then of the wrong arity, or a term that is no record at all.
shaped(Term) ->
    case rand:uniform(16) of
        1 -> erlang:append_element(Term, arbitrary());
        2 when tuple_size(Term) > 2 -> erlang:delete_element(tuple_size(Term), Term);
        3 -> arbitrary();
        _ -> Term
    end.

%% The tag a term carries where a record carries it, as the core reads it; a term with
%% none is answered under none.
tag_of(Term) when is_tuple(Term), tuple_size(Term) >= 2 -> element(2, Term);
tag_of(_) -> none.

%% The keeper's answer to a record it holds, or to an alias it never held.
answer(#{waits := Waits} = S) ->
    Alias = case maps:keys(Waits) of
                [] -> make_ref();
                Keys -> pick([make_ref() | Keys])
            end,
    Result = pick([{ok, <<"line">>}, {ok, binary:copy(<<1>>, 40)}, {ok, 1, 0}, {ok, 4, 0}, {error, eio},
                   {error, not_an_errno}, arbitrary(), {ok, <<>>}]),
    core(S#{waits := maps:remove(Alias, Waits)}, fun(O) -> erx_fs_owner:answered(Alias, Result, O) end).

keeper_down(#{waits := Waits} = S) ->
    case maps:keys(Waits) of
        [] -> S;
        Keys ->
            Alias = pick(Keys),
            core(S#{waits := maps:remove(Alias, Waits)}, fun(O) -> erx_fs_owner:keeper_down(Alias, O) end)
    end.

%% A client domain's end: its records go unanswered, so it awaits none, though their
%% keepers still answer them (to no one), and its grants
%% go; it is given one grant back, as its next incarnation would be.
domain_down(S) ->
    Domain = pick(?REMOTE),
    #{awaiting := Awaiting, grants := Grants} = S1 =
        core(S, fun(O) -> erx_fs_owner:domain_down(Domain, O) end),
    give_back(Domain, S1#{awaiting := maps:filter(fun({D, _}, _) -> D =/= Domain end, Awaiting),
                          grants := maps:filter(fun(_, D) -> D =/= Domain end, Grants)}).

%% A caller's end: its records a keeper holds go unanswered, so it awaits none.
caller_down(#{callers := Callers} = S) ->
    Caller = pick(Callers),
    #{awaiting := Awaiting} = S1 = core(S, fun(O) -> erx_fs_owner:caller_down(Caller, O) end),
    S1#{awaiting := maps:filter(fun(_, #awaited{from = From}) -> From =/= Caller end, Awaiting)}.

%% A grant taken back, or a number no grant has: its number names no grant from then on,
%% and a grant taken back is given back to its domain under a new number.
revoke(#{grants := Grants} = S) ->
    No = pick([99 | maps:keys(Grants)]),
    S1 = core(S#{grants := maps:remove(No, Grants)}, fun(O) -> erx_fs_owner:revoke(No, O) end),
    case Grants of
        #{No := Domain} -> give_back(Domain, S1);
        #{} -> S1
    end.

%% One step of the core, its effects performed and checked.
core(#{owner := Owner} = S, Step) ->
    {Effects, Owner1} = try Step(Owner)
                        catch Class:Reason:Stack -> fail(raised, {Class, Reason, Stack})
                        end,
    lists:foldl(fun effect/2, S#{owner := Owner1}, Effects).

%% Effects -------------------------------------------------------------------

%% The connection takes some of the replies, now and then none, and the rest stay rows
%% until lane_ready/2 sends them again; in a fixed case, `take` all, it takes them all.
%% The opens all of them answer are the domain's from now on, taken or not.
effect({send, Domain, Replies}, #{owner := O, take := Take} = S) ->
    Taken = case {Take, rand:uniform(4)} of
                {some, 1} -> rand:uniform(length(Replies) + 1) - 1;
                _ -> length(Replies)
            end,
    {Took, _} = lists:split(Taken, Replies),
    S0 = lists:foldl(fun({_, Tag, Reply}, Acc) -> opened(Domain, Tag, Reply, Acc) end, S, Replies),
    S1 = lists:foldl(fun({From, Tag, Reply}, Acc) -> replied(Domain, From, Tag, Reply, Acc) end, S0, Took),
    S1#{owner := erx_fs_owner:sent(Domain, Taken, O)};
effect({send_once, From, Tag, Reply}, #{dup := Dup, awaiting := Awaiting} = S) ->
    Domain = domain_of(From, S),
    Key = {Domain, key(Tag)},
    case Awaiting of
        _ when Key =:= Dup ->
            is_error(Reply) orelse fail(record_on_a_held_tag_answered, {Tag, Reply}),
            S;
        #{Key := #awaited{tag = Tag, from = From}} when Domain =:= own ->
            replied(own, From, Tag, Reply, opened(own, Tag, Reply, S));
        #{Key := #awaited{tag = Tag}} ->
            is_error(Reply) orelse fail(row_less_reply_not_an_error, {Tag, Reply}),
            S#{awaiting := maps:remove(Key, Awaiting)};
        #{} ->
            fail(reply_to_no_awaited_record, {Domain, Tag, Reply, maps:get(Key, Awaiting, none)})
    end;
effect({wait, Domain, Tag, _Keeper, _Request}, #{owner := O, waits := Waits} = S) ->
    %% A keeper is handed only a record on a wait entry or of the own domain, so no work
    %% entry waits for another party.
    case Tag of
        {work, _, _} -> fail(keeper_handed_a_work_entry, Tag);
        _ -> ok
    end,
    Alias = make_ref(),
    reached(wait, S#{owner := erx_fs_owner:waiting(Domain, Tag, Alias, O), waits := Waits#{Alias => {Domain, key(Tag)}}});
effect({flush, _Keeper, Alias}, #{waits := Waits} = S) ->
    is_map_key(Alias, Waits) orelse fail(flush_of_no_held_record, Alias),
    %% A flushed record stays held until its keeper answers it, now or when its
    %% effect ends; a second flush of it, from another end of its open, is harmless.
    S;
effect({monitor, _}, S) ->
    S;
effect({demonitor, _}, S) ->
    S;
effect(Other, _S) ->
    fail(unknown_effect, Other).

%% A reply on a row: to a record its domain awaits, under its tag, in its shapes, and an
%% error for a record that names another domain's grant or open.
replied(Domain, From, Tag, Reply, #{awaiting := Awaiting, dups := Dups} = S) ->
    Key = {Domain, key(Tag)},
    case Awaiting of
        #{Key := #awaited{tag = Tag, from = From, term = Term, foreign = Foreign}} ->
            check_shape(Term, Reply),
            Foreign andalso not is_error(Reply) andalso fail(another_domains_name_served, {Domain, Term, Reply}),
            served(Term, Reply, S#{awaiting := maps:remove(Key, Awaiting)});
        %% Another tag on an entry whose record is awaited: only a record sent on the
        %% entry while it was held can have made that row.
        #{Key := #awaited{tag = Awaited}} when Awaited =/= Tag ->
            fail(record_on_a_held_tag_answered, {Domain, Tag, Reply, Awaited});
        #{} when is_map_key({Domain, Tag}, Dups) ->
            fail(record_on_a_held_tag_answered, {Domain, Tag, Reply});
        #{} ->
            fail(reply_to_no_awaited_record, {Domain, Tag, Reply, maps:get(Key, Awaiting, none)})
    end.

%% A read or a write served counts as reached.
served(Term, {ok, _}, S) when element(1, Term) =:= read -> reached(read, S);
served(Term, {ok, _, _}, S) when element(1, Term) =:= write -> reached(write, S);
served(_, _, S) -> S.

reached(What, #{reached := Reached} = S) ->
    S#{reached := maps:update_with(What, fun(N) -> N + 1 end, Reached)}.

check_shape(Term, Reply) ->
    case erx_file_grammar:decode(owner, Term) of
        {ok, Record} ->
            case erx_file_grammar:decode_reply(owner, Record, Reply) of
                {ok, _} -> ok;
                _ -> is_error(Reply) orelse fail(reply_outside_its_shapes, {Term, Reply})
            end;
        _ ->
            is_error(Reply) orelse fail(refused_record_answered, {Term, Reply})
    end.

%% Whether Term names, when it is sent, a grant that is not Domain's, or an open number
%% another domain was given and Domain cannot hold: such a record is answered an error,
%% whatever comes after. Each domain's opens are numbered from 0 in the order the core
%% makes them, so Domain holds no number as large as the count of opens it asked for;
%% the replies it was seen given are no guide, since a blocked connection keeps some.
foreign(Domain, Term, #{grants := Grants, opened := Opened, asked := Asked}) ->
    Bound = maps:get(Domain, Asked),
    Others = [N || D := Ns <- Opened, D =/= Domain, N := _ <- Ns],
    Grant = fun(No) -> maps:get(No, Grants, none) =/= Domain end,
    Open = fun(N) -> is_integer(N) andalso N >= Bound andalso lists:member(N, Others) end,
    lists:any(fun({grant, No, _, _}) -> Grant(No);
                 ({open, N, _, _}) -> Open(N);
                 (_) -> false
              end, fields(Term))
        orelse lists:any(Open, opens_of(Term)).

%% A mkdir, with hold when its name is of odd length, which draws no number of its own.
held_or_not(Place, Name) when is_binary(Name) -> {mkdir, Place, Name, 8#755, byte_size(Name) rem 2 =:= 1};
held_or_not(Place, Name) -> {mkdir, Place, Name, 8#755, false}.

%% A record that makes an open when it succeeds: an open, or a mkdir with hold.
asks_open({open, _, _, _, _, _}) -> 1;
asks_open({mkdir, _, _, _, _, true}) -> 1;
asks_open(_) -> 0.

fields(Term) when is_tuple(Term) -> tuple_to_list(Term);
fields(_) -> [].

%% The open a record that works on an open names first, after its tag.
opens_of(Term) when is_tuple(Term), tuple_size(Term) > 2 ->
    case lists:member(element(1, Term), [close, read, write, readdir, remove]) of
        true -> [element(3, Term)];
        false -> []
    end;
opens_of(_) -> [].

%% An open the core answered Domain joins the opens Domain's later records use, the
%% latest eight, and the numbers Domain was ever given.
opened(Domain, Tag, {ok, N, _}, #{awaiting := Awaiting} = S) when is_integer(N) ->
    Key = {Domain, key(Tag)},
    case Awaiting of
        #{Key := #awaited{term = Term}} ->
            opened_by(asks_open(Term), Domain, N, S);
        #{} ->
            S
    end;
opened(_, _, _, S) ->
    S.

opened_by(0, _, _, S) ->
    S;
opened_by(1, Domain, N, #{opens := Opens, opened := Opened} = S) ->
    S#{opens := Opens#{Domain := lists:sublist([N | maps:get(Domain, Opens)], 8)},
               opened := Opened#{Domain := (maps:get(Domain, Opened))#{N => true}}}.

is_error({error, Errno}) -> is_atom(Errno);
is_error(_) -> false.

%% A check that failed, by its name, which a seeded fault's verdict reads.
fail(Check, What) ->
    erlang:error({Check, What}).

%% Records -------------------------------------------------------------------

%% A record without its tag from Domain: one of the grammar's, mostly on the sender's own
%% opens and grants and the pipe and files, with a field replaced by an arbitrary term now
%% and then.
record(#{opens := Opens} = S, Domain) ->
    Place = fun() -> place(S, Domain) end,
    Open = case rand:uniform(5) of
               1 -> pick(lists:append(maps:values(Opens)));
               _ -> pick(maps:get(Domain, Opens))
           end,
    Record = case rand:uniform(16) of
                 N when N =< 4 -> {open, Place(), pick([read, read, write, rdwr, none]), flags(), 8#644};
                 5 -> {close, Open};
                 N when N =< 8 -> {read, Open, rand:uniform(8) - 1, rand:uniform(16)};
                 N when N =< 10 -> {write, Open, rand:uniform(8) - 1, pick([<<"x">>, <<"data">>])};
                 11 -> {getattr, Place()};
                 12 -> {setattr, Place(), pick([#{mode => 8#600}, #{size => 0}, #{mtime => {1, 2}}])};
                 13 -> {readdir, Open, 0, pick([0, 30, 4096])};
                 14 -> held_or_not(Place(), name());
                 15 -> pick([{unlink, Place(), name(), pick([true, false])}, {rename, Place(), name(), Place(), name()}]);
                 16 -> pick([{remove, Open}, {statfs, Place()}])
             end,
    case rand:uniform(10) of
        1 -> setelement(rand:uniform(tuple_size(Record)), Record, arbitrary());
        _ -> Record
    end.

%% A place: mostly under one of the sender's own grants, at the pipe or a file.
place(#{opens := Opens, grants := Grants}, Domain) ->
    Own = [No || No := D <- Grants, D =:= Domain],
    case rand:uniform(4) of
        1 -> {open, pick(maps:get(Domain, Opens)), names(), link()};
        2 -> {grant, pick([11, 12, 21, 22, 99 | maps:keys(Grants)]), names(), link()};
        _ -> {grant, pick([99 | Own] ++ Own ++ Own), names(), link()}
    end.

link() ->
    pick([follow, nofollow]).

names() ->
    case rand:uniform(5) of
        1 -> [<<"p">>];
        2 -> [<<"a">>, <<"f">>];
        3 -> [<<"top">>];
        _ -> [name() || _ <- lists:seq(1, rand:uniform(3) - 1)]
    end.

flags() ->
    [F || F <- [create, excl, trunc, append, directory], rand:uniform(4) =:= 1].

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
