%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_file_sender_core).
-moduledoc """
The decisions of a domain's sender (docs/design-file-requests.md,
"Crossings" and "Admission"), pure: every record the domain's callers send
to an owner of another domain passes here, and each step answers the
effects that follow and the next state. erx_file_sender is its process.

For each destination domain the core keeps two pools of `Size` entries
(`file_records`, 16): work entries, and wait entries for records that wait
for another party: a lock that asks to wait (erx_file_grammar:pool/1), and
a read or a write its owner answered `held` on a work entry, which a
tree's keeper will hold. A record takes an entry of its pool and is sent
with the entry's tag, `{Pool, Entry, Generation}`; a lock that asks to
wait and finds every wait entry taken takes a work entry, which the owner
answers at once. A record that finds every work entry taken waits in the
domain's queue, in the order it came, and is sent when a reply frees one;
a held record waits the same way in the domain's queue for a wait entry,
holding no work entry. So the domain's records at that domain never pass
the pools, whichever callers made them and whichever owners take them.

An entry is freed only at its reply, or with every entry at its owner when
the owner ends, and then answers `{error, eio}`. The core learns of that
end by one monitor of the owner, asked for with the first record sent
there and kept until the owner ends, which also ends with its domain's
connection; so a record at an owner already monitored crosses the domains
alone, and its reply alone comes back. At a `held` reply the record
is sent again on a wait entry, unless its caller has ended or cancelled it.
A `cancel` takes no entry and frees none: it goes only for a record on a
wait entry, once, on its own tag. Generations come from one counter for
every entry, so no tag repeats within 2^32 records whichever pools the
core forgets.

For each caller the core keeps how many of its records are queued or in
flight and the opens it holds at other domains: an `open`'s reply, or a
`mkdir`'s with `hold`, adds one, the caller's `close` takes it away. It
asks for a monitor of a caller while the caller has either. At a caller's
end its records lose their destination, each of its records on a wait
entry is cancelled, none answered `held` is sent again, and each of its
opens is closed; an open whose reply finds its caller gone is closed too.
A reply whose tag names no entry in flight of that domain is dropped and
counted.

Effects, in order; a step answers its callers before it sends anything:
* `{send, Owner, Record}`: the tagged record, or a `cancel`, to its owner.
* `{reply, Caller, Ref, Reply}`: the reply to the record the caller sent
  under `Ref`, held to its record by erx_file_grammar:decode_reply/3.
* `{monitor, Role, Pid}` and `{demonitor, Role, Pid}`: begin or end the
  one monitor of Pid as a caller or as an owner, the Role. A process's
  end in a role, reported by down/3, ends that monitor, so no demonitor
  follows it; an owner's monitor ends only so.
""".

-export([new/1, submit/6, cancel/3, reply/4, down/3, info/1]).
-export_type([core/0, effect/0, domain/0, role/0]).

-type domain() :: term().
-type role() :: caller | owner.
%% Where a record's reply goes: the caller and the reference it sent the
%% record under, or none once the caller has ended.
-type to() :: {pid(), reference()} | none.
-type effect() :: {send, pid(), tuple()}
                | {reply, pid(), reference(), term()}
                | {monitor, role(), pid()}
                | {demonitor, role(), pid()}.

%% A record for an owner, and where its reply goes: queued, its tag not yet
%% set, or in flight on an entry, tagged; marked once its caller cancels it,
%% and held once its owner answered it held, so it takes only a wait entry.
-record(entry, {owner :: pid(), record :: tuple(), to :: to(), cancelled = false :: boolean(),
                held = false :: boolean()}).
%% One pool of one destination domain: its entries in flight and the free
%% ones.
-record(pool, {held = #{} :: #{non_neg_integer() => #entry{}},
               free :: [non_neg_integer()]}).
%% queue: the records waiting for a work entry, or a wait entry for a lock;
%% held: the held records waiting for a wait entry.
-record(peer, {work :: #pool{}, wait :: #pool{},
               queue = queue:new() :: queue:queue(#entry{}),
               held = queue:new() :: queue:queue(#entry{})}).
%% A caller's records queued or in flight, and its opens at other domains,
%% each with the domain of its owner.
-record(caller, {records = 0 :: non_neg_integer(),
                 opens = #{} :: #{{pid(), non_neg_integer()} => domain()}}).
%% fresh: the peer of a domain with nothing in flight or queued, its pools
%% all free, built once: a domain's peer is forgotten each time it falls
%% idle, so one caller's records one at a time would otherwise rebuild it
%% for each.
-record(core, {fresh :: #peer{},
               peers = #{} :: #{domain() => #peer{}},
               callers = #{} :: #{pid() => #caller{}},
               %% Each owner a record was sent to that has not ended, monitored,
               %% and its domain.
               owners = #{} :: #{pid() => domain()},
               %% The generation of the next record sent.
               generation = 0 :: non_neg_integer(),
               dropped = 0 :: non_neg_integer(),
               %% The step's effects so far, latest first.
               out = [] :: [effect()]}).

-opaque core() :: #core{}.

-define(GENERATION_MAX, 16#ffffffff).

-doc "A sender with no records, whose pools have `Size` entries each.".
-spec new(pos_integer()) -> core().
new(Size) ->
    Pool = #pool{free = lists:seq(0, Size - 1)},
    #core{fresh = #peer{work = Pool, wait = Pool}}.

-doc """
Record, a record of erx_file_grammar's table whose tag the core sets, from
Caller under Ref for Owner of Domain: sent at once on an entry of its
pool, or queued for a work entry. A `close` takes its open off the
caller's opens. A `cancel` is the core's alone and is not handed here.
""".
-spec submit(pid(), reference(), domain(), pid(), tuple(), core()) -> {[effect()], core()}.
submit(Caller, Ref, Domain, Owner, Record, Core) ->
    Core1 = caller(Caller,
                   fun(#caller{records = N} = C) -> closing(Owner, Record, C#caller{records = N + 1}) end,
                   Core),
    finish(admit(#entry{owner = Owner, record = Record, to = {Caller, Ref}}, Domain, Core1)).

-doc """
The caller's cancel of the record it sent under Ref, acting by where the
record is: on a wait entry, a `cancel` to its owner, once, and the entry
stays until the owner answers it; on a work entry or queued for one, a mark,
so that a `held` answer is answered `{error, eintr}` in place of sending it
again; queued for a wait entry, `{error, eintr}` at once, never sent.
""".
-spec cancel(pid(), reference(), core()) -> {[effect()], core()}.
cancel(Caller, Ref, #core{peers = Peers} = Core) ->
    Mine = fun(#entry{to = To}) -> To =:= {Caller, Ref} end,
    Mark = fun(E) -> case Mine(E) of true -> E#entry{cancelled = true}; false -> E end end,
    Core1 = maps:fold(
              fun(Domain, #peer{work = Work, wait = Wait, queue = Queue, held = Held} = Peer, C) ->
                      %% A queued lock that asks to wait may yet take a wait entry, so it
                      %% ends here as a held record waiting for one does.
                      ForWait = fun(#entry{record = R} = E) -> Mine(E) andalso erx_file_grammar:pool(R) =:= wait end,
                      {Unsent, Queued} = lists:partition(ForWait, queue:to_list(Queue)),
                      {Gone, Kept} = lists:partition(Mine, queue:to_list(Held)),
                      Peer1 = Peer#peer{work = Work#pool{held = maps:map(fun(_, E) -> Mark(E) end, Work#pool.held)},
                                        queue = queue:from_list(lists:map(Mark, Queued)),
                                        held = queue:from_list(Kept)},
                      C1 = answered(Domain, [{E, {error, eintr}} || E <- Unsent ++ Gone], put_peer(Domain, Peer1, C)),
                      lists:foldl(fun(Entry, Acc) -> cancelled(Domain, Entry, Acc) end, C1,
                                  [Entry || Entry := E <- Wait#pool.held, Mine(E)])
              end, Core, Peers),
    finish(Core1).

-doc """
A reply that arrived from Domain for Tag, both untrusted: taken only for
an entry in flight of that domain whose record carries Tag, else dropped
and counted. Taking it frees the entry, sends the next queued record on
the freed entry, and passes the reply, held to its record, to the
caller, or closes again an open made for a caller that has ended. A
`held` reply sends the record again on a wait entry instead, or answers
its caller `{error, eintr}` if it cancelled the record, or drops it if
the caller has ended. The caller's answer comes before every other effect.
""".
-spec reply(domain(), term(), term(), core()) -> {[effect()], core()}.
reply(Domain, Tag, Reply, #core{peers = Peers, dropped = Dropped} = Core) ->
    case in_flight(Tag, Peers, Domain) of
        {ok, Pool, Entry} ->
            {#entry{record = Record} = E, Core1} = free(Domain, Pool, Entry, Core),
            finish(take_reply(Domain, E, erx_file_grammar:decode_reply(owner, Record, Reply), Core1));
        none ->
            finish(Core#core{dropped = Dropped + 1})
    end.

-doc """
The end of Pid in Role, whose monitor the core asked for. A caller's
records lose their destination, its waiting locks are cancelled and its
opens closed. Every entry in flight at an owner is freed and answers
`{error, eio}`, and queued records take the freed entries.
""".
-spec down(role(), pid(), core()) -> {[effect()], core()}.
down(caller, Pid, Core) ->
    finish(caller_down(Pid, Core));
down(owner, Pid, Core) ->
    finish(owner_down(Pid, Core)).

-doc """
What the sender holds: entries in flight and records queued over every
domain, the callers and owners it monitors, and the replies it dropped.
""".
-spec info(core()) -> #{held := non_neg_integer(), queued := non_neg_integer(),
                        callers := non_neg_integer(), owners := non_neg_integer(),
                        dropped := non_neg_integer()}.
info(#core{peers = Peers, callers = Callers, owners = Owners, dropped = Dropped}) ->
    #{held => lists:sum([map_size(Work) + map_size(Wait)
                         || _ := #peer{work = #pool{held = Work}, wait = #pool{held = Wait}} <- Peers]),
      queued => lists:sum([queue:len(Queue) + queue:len(Held) || _ := #peer{queue = Queue, held = Held} <- Peers]),
      callers => map_size(Callers), owners => map_size(Owners), dropped => Dropped}.

%% A freed entry's decoded reply. A record its owner answered held is
%% dropped once its caller has ended, answered eintr if its caller
%% cancelled it, or else sent again on a wait entry, behind the queued
%% records the freed entry lets go.
take_reply(Domain, #entry{to = none}, {ok, held}, Core) ->
    refill(Domain, Core);
take_reply(Domain, #entry{cancelled = true} = E, {ok, held}, Core) ->
    answered(Domain, [{E, {error, eintr}}], Core);
take_reply(Domain, E, {ok, held}, Core) ->
    admit(E#entry{held = true}, Domain, refill(Domain, Core));
take_reply(Domain, E, {ok, Valid}, Core) ->
    answered(Domain, [{E, Valid}], Core);
take_reply(Domain, E, {error, eio} = Invalid, Core) ->
    answered(Domain, [{E, Invalid}], Core).

%%% Admission

%% Sends Item on an entry of its pool, or queues it when the pool it needs
%% is full: a held record for a wait entry, any other for a work entry. A
%% queued record means its pool is full, so a record never passes one that
%% came before it for the same pool.
admit(#entry{held = true} = Item, Domain, Core) ->
    #peer{held = Held} = Peer = peer(Domain, Core),
    case available(Item, Peer) of
        none -> put_peer(Domain, Peer#peer{held = queue:in(Item, Held)}, Core);
        PoolName -> send(PoolName, Item, Domain, Peer, Core)
    end;
admit(Item, Domain, Core) ->
    #peer{queue = Queue} = Peer = peer(Domain, Core),
    case available(Item, Peer) of
        none -> put_peer(Domain, Peer#peer{queue = queue:in(Item, Queue)}, Core);
        PoolName -> send(PoolName, Item, Domain, Peer, Core)
    end.

%% The pool Item takes an entry of now: a held record only a wait entry; a
%% lock that asks to wait a wait entry while one is free, else a work entry
%% while one is free, as any other record.
available(#entry{held = true}, #peer{wait = #pool{free = Free}}) ->
    case Free of
        [_ | _] -> wait;
        [] -> none
    end;
available(#entry{record = Record}, #peer{work = Work, wait = Wait}) ->
    case {erx_file_grammar:pool(Record), Wait, Work} of
        {wait, #pool{free = [_ | _]}, _} -> wait;
        {_, _, #pool{free = [_ | _]}} -> work;
        {_, _, _} -> none
    end.

send(PoolName, #entry{owner = Owner, record = Record} = Item, Domain, Peer,
     #core{generation = Generation} = Core) ->
    #pool{held = Held, free = [Entry | Free]} = Pool = pool(PoolName, Peer),
    Tagged = setelement(2, Record, {PoolName, Entry, Generation}),
    Pool1 = Pool#pool{held = Held#{Entry => Item#entry{record = Tagged}}, free = Free},
    Core1 = put_peer(Domain, put_pool(PoolName, Pool1, Peer),
                     Core#core{generation = (Generation + 1) band ?GENERATION_MAX}),
    watch(Owner, Domain, emit({send, Owner, Tagged}, Core1)).

%% Sends the queued records of each queue, oldest first, while each finds
%% an entry, then forgets a domain with nothing in flight or queued; the one
%% generation counter keeps its next tags new.
refill(Domain, Core) ->
    forget(Domain, refill(#peer.held, Domain, refill(#peer.queue, Domain, Core))).

refill(Field, Domain, #core{peers = Peers} = Core) ->
    Peer = map_get(Domain, Peers),
    case queue:out(element(Field, Peer)) of
        {{value, Item}, Rest} ->
            case available(Item, Peer) of
                none -> Core;
                PoolName -> refill(Field, Domain, send(PoolName, Item, Domain, setelement(Field, Peer, Rest), Core))
            end;
        {empty, _} ->
            Core
    end.

forget(Domain, #core{peers = Peers} = Core) ->
    case map_get(Domain, Peers) of
        #peer{work = #pool{held = Work}, wait = #pool{held = Wait}, queue = Queue, held = Held}
          when Work =:= #{}, Wait =:= #{} ->
            case queue:is_empty(Queue) andalso queue:is_empty(Held) of
                true -> Core#core{peers = maps:remove(Domain, Peers)};
                false -> Core
            end;
        #peer{} ->
            Core
    end.

%% The pool and entry of Domain that Tag names, when a record is in flight
%% on it with that very tag. Tag is untrusted: any term.
in_flight({PoolName, Entry, _} = Tag, Peers, Domain) when PoolName =:= work; PoolName =:= wait ->
    case Peers of
        #{Domain := Peer} ->
            case pool(PoolName, Peer) of
                #pool{held = #{Entry := #entry{record = Record}}} when element(2, Record) =:= Tag ->
                    {ok, PoolName, Entry};
                #pool{} ->
                    none
            end;
        #{} ->
            none
    end;
in_flight(_, _, _) ->
    none.

%% Frees an entry: the record that was in flight on it and the state
%% without it.
free(Domain, PoolName, Entry, #core{peers = Peers} = Core) ->
    Peer = map_get(Domain, Peers),
    #pool{held = #{Entry := E} = Held, free = Free} = Pool = pool(PoolName, Peer),
    Pool1 = Pool#pool{held = maps:remove(Entry, Held), free = [Entry | Free]},
    {E, put_peer(Domain, put_pool(PoolName, Pool1, Peer), Core)}.

%% The one way a step answers records that have left their pools, each
%% with its answer: every live caller's answer first, then the queued
%% records that the freed entries let go, then what each answered record
%% leaves (settle/4). An open made for a caller that has ended is so closed
%% behind the queued records, never ahead of them.
answered(Domain, Answered, Core) ->
    Replied = lists:foldl(fun({E, Answer}, C) -> reply_to_caller(E, Answer, C) end, Core, Answered),
    lists:foldl(fun({E, Answer}, C) -> settle(Domain, E, Answer, C) end, refill(Domain, Replied), Answered).

reply_to_caller(#entry{to = {Caller, Ref}}, Answer, Core) ->
    emit({reply, Caller, Ref, Answer}, Core);
reply_to_caller(#entry{to = none}, _, Core) ->
    Core.

%% What an answered entry leaves: its caller's count and opens, or the close
%% of an open made for a caller that has ended.
settle(Domain, #entry{to = {Caller, _}, owner = Owner, record = Record}, Answer, Core) ->
    caller(Caller, fun(#caller{records = N} = C) -> opened(Domain, Owner, Record, Answer, C#caller{records = N - 1}) end,
           Core);
settle(Domain, #entry{to = none, owner = Owner, record = Record}, Answer, Core) ->
    case made_open(Record, Answer) of
        {ok, Open} -> admit(#entry{owner = Owner, record = {close, none, Open}, to = none}, Domain, Core);
        none -> Core
    end.

%% The open a record's answer made, which its caller holds: an open's, or a
%% mkdir's with hold. No other answer makes one.
made_open({open, _, _, _, _, _}, {ok, Open, _}) -> {ok, Open};
made_open({mkdir, _, _, _, _, true}, {ok, Open, _}) -> {ok, Open};
made_open(_, _) -> none.

%%% Callers

%% Applies Update to Caller's record, monitoring a caller that gains its
%% first record or open and forgetting one left with neither: the one place
%% a caller's record changes while it lives.
caller(Caller, Update, #core{callers = Callers} = Core) ->
    {Known, C} = case Callers of
                     #{Caller := Found} -> {true, Found};
                     #{} -> {false, #caller{}}
                 end,
    case {Known, Update(C)} of
        {true, #caller{records = 0, opens = Opens}} when Opens =:= #{} ->
            emit({demonitor, caller, Caller}, Core#core{callers = maps:remove(Caller, Callers)});
        {false, #caller{records = 0, opens = Opens}} when Opens =:= #{} ->
            Core;
        {true, C1} ->
            Core#core{callers = Callers#{Caller := C1}};
        {false, C1} ->
            emit({monitor, caller, Caller}, Core#core{callers = Callers#{Caller => C1}})
    end.

closing(Owner, {close, _, Open}, #caller{opens = Opens} = C) ->
    C#caller{opens = maps:remove({Owner, Open}, Opens)};
closing(_, _, C) ->
    C.

opened(Domain, Owner, Record, Answer, #caller{opens = Opens} = C) ->
    case made_open(Record, Answer) of
        {ok, Open} -> C#caller{opens = Opens#{{Owner, Open} => Domain}};
        none -> C
    end.

%% A caller's end: its entries in flight and queued records lose their
%% destination, its held records waiting for a wait entry are dropped, its
%% records on wait entries are cancelled, and its opens are closed.
caller_down(Caller, #core{callers = Callers} = Core) ->
    case Callers of
        #{Caller := #caller{opens = Opens}} ->
            Core1 = maps:fold(fun(Domain, Peer, C) -> detach(Caller, Domain, Peer, C) end,
                              Core#core{callers = maps:remove(Caller, Callers)}, Core#core.peers),
            maps:fold(fun({Owner, Open}, Domain, C) ->
                              admit(#entry{owner = Owner, record = {close, none, Open}, to = none}, Domain, C)
                      end,
                      Core1, Opens);
        #{} ->
            Core
    end.

detach(Caller, Domain, #peer{work = Work, wait = Wait, queue = Queue, held = HeldQueue} = Peer, Core) ->
    Gone = fun(#entry{to = {Pid, _}}) -> Pid =:= Caller; (#entry{to = none}) -> false end,
    Lose = fun(E) ->
                   case Gone(E) of
                       true -> E#entry{to = none};
                       false -> E
                   end
           end,
    Peer1 = Peer#peer{work = Work#pool{held = maps:map(fun(_, E) -> Lose(E) end, Work#pool.held)},
                      wait = Wait#pool{held = maps:map(fun(_, E) -> Lose(E) end, Wait#pool.held)},
                      queue = queue:from_list(lists:map(Lose, queue:to_list(Queue))),
                      held = queue:filter(fun(E) -> not Gone(E) end, HeldQueue)},
    Waiting = [Entry || Entry := E <- Wait#pool.held, Gone(E)],
    lists:foldl(fun(Entry, C) -> cancelled(Domain, Entry, C) end, put_peer(Domain, Peer1, Core), Waiting).

%% The one cancel of the record on wait entry Entry, on its own tag. It
%% frees nothing: the owner answers the record, and that frees it.
cancelled(Domain, Entry, #core{peers = Peers} = Core) ->
    #peer{wait = #pool{held = Held} = Wait} = Peer = map_get(Domain, Peers),
    case map_get(Entry, Held) of
        #entry{cancelled = true} ->
            Core;
        #entry{owner = Owner, record = Record} = E ->
            Peer1 = Peer#peer{wait = Wait#pool{held = Held#{Entry := E#entry{cancelled = true}}}},
            emit({send, Owner, {cancel, element(2, Record)}}, put_peer(Domain, Peer1, Core))
    end.

%%% Owners

%% The monitor of an owner a record is sent to, asked for once and kept
%% until the owner ends: an owner is a tree's, which lives as long as the
%% tree, so the monitors held are one for each live tree the domain uses.
watch(Owner, Domain, #core{owners = Owners} = Core) ->
    case Owners of
        #{Owner := _} -> Core;
        #{} -> emit({monitor, owner, Owner}, Core#core{owners = Owners#{Owner => Domain}})
    end.

%% An owner's end: every entry in flight at it is freed and answers eio,
%% and then queued records take the freed entries. The opens
%% callers hold there stay until each caller closes them or ends, and that
%% close answers eio as a record for an ended owner does.
owner_down(Owner, #core{owners = Owners} = Core) ->
    case Owners of
        #{Owner := Domain} ->
            #peer{work = Work, wait = Wait, held = HeldQueue} = Peer = peer(Domain, Core),
            Keys = [{Name, Entry} || {Name, #pool{held = Held}} <- [{work, Work}, {wait, Wait}],
                                     Entry := #entry{owner = O} <- Held, O =:= Owner],
            %% A held record waiting to be sent again to the ended owner ends too.
            {Unsent, Kept} = lists:partition(fun(#entry{owner = O}) -> O =:= Owner end, queue:to_list(HeldQueue)),
            Core0 = put_peer(Domain, Peer#peer{held = queue:from_list(Kept)}, Core#core{owners = maps:remove(Owner, Owners)}),
            {Freed, Core1} = lists:mapfoldl(fun({Name, Entry}, C) -> free(Domain, Name, Entry, C) end, Core0, Keys),
            answered(Domain, [{E, {error, eio}} || E <- Freed ++ Unsent], Core1);
        #{} ->
            Core
    end.

%%% State

peer(Domain, #core{peers = Peers, fresh = Fresh}) ->
    case Peers of
        #{Domain := Peer} -> Peer;
        #{} -> Fresh
    end.

put_peer(Domain, Peer, #core{peers = Peers} = Core) ->
    Core#core{peers = Peers#{Domain => Peer}}.

pool(work, #peer{work = Pool}) -> Pool;
pool(wait, #peer{wait = Pool}) -> Pool.

put_pool(work, Pool, Peer) -> Peer#peer{work = Pool};
put_pool(wait, Pool, Peer) -> Peer#peer{wait = Pool}.

emit(Effect, #core{out = Out} = Core) ->
    Core#core{out = [Effect | Out]}.

finish(#core{out = Out} = Core) ->
    {lists:reverse(Out), Core#core{out = []}}.
