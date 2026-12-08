%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_file_sender).
-moduledoc """
A domain's sender (docs/design-file-requests.md, "Crossings"): the one
process through which every file record of the domain for an owner of
another domain goes while records travel as messages. Its decisions are
erx_file_sender_core's; this process carries them out.

A caller hands it a record with send/2 and gets the reply as
`?ERX_FILE_MSG_ANSWER(Ref, Reply)`, Ref being what send/2 returned. The
sender sends the owner `?ERX_FILE_MSG_RECORD(Sender, Record)`, the record
tagged with its entry, and takes the owner's `?ERX_FILE_MSG_REPLY(Tag,
Reply)`, which arrives from another domain as `{erx_origin, D,
?ERX_FILE_MSG_REPLY(Tag, Reply)}`; D, which the receiving runtime sets, is
the domain the reply is taken for. These shapes, and the messages of
send/2 and cancel/1, are abi/protocols/file.txt's messages, defined in
erx_abi.hrl. Any other message is dropped.

A caller reaches an owner of its own domain directly, never through the
sender (docs/design-file-requests.md#crossings): that owner's reply comes
in no envelope, so a record for one is refused at once.

It runs with `async_dist` set, so no send or monitor towards a domain
whose connection is busy suspends it: the pools bound what it queues on
a connection, and it goes on with records for every other domain.

kernel_sup starts it in every domain, ahead of kernel_safe_sup and so before
the namespace, as a permanent child whose end ends the runtime:
start_link/0 starts it registered locally as erx_file_sender, with each
owner's domain from erx:owner/1.
""".

-behaviour(gen_server).

-export([start_link/0, start_link/1, send/2, cancel/1, info/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-include("generated/erx_abi.hrl").

-record(state, {core :: erx_file_sender_core:core(),
                domain_of :: fun((pid()) -> erx_file_sender_core:domain()),
                %% The monitor of each process the core watches, in its role.
                monitors = #{} :: #{{erx_file_sender_core:role(), pid()} => reference()}}).

-doc "Starts the domain's sender, registered locally.".
-spec start_link() -> gen_server:start_ret().
start_link() ->
    start_link(fun erx:owner/1).

-doc """
Starts the sender registered locally, with DomainOf giving each owner's
domain, the domain its replies arrive from: erx:owner/1, or a host test's
stand-in for it.
""".
-spec start_link(fun((pid()) -> erx_file_sender_core:domain())) -> gen_server:start_ret().
start_link(DomainOf) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, DomainOf, []).

-doc """
Hands Record to the sender for Owner, a process of another domain. Record
is a record of erx_file_grammar's table whose tag, its second element,
the sender sets. The reply comes back as `?ERX_FILE_MSG_ANSWER(Ref,
Reply)`; a record the sender cannot tag, a `cancel`, which is the
sender's alone, or a record for an owner of the sender's own domain
answers `{error, einval}` at once.
""".
-spec send(pid(), tuple()) -> reference().
send(Owner, Record) ->
    Ref = make_ref(),
    ?MODULE ! ?ERX_FILE_MSG_SEND(self(), Ref, Owner, Record),
    Ref.

-doc """
Cancels the caller's record sent under Ref when it is a lock waiting on a
wait entry; its reply still comes.
""".
-spec cancel(reference()) -> ok.
cancel(Ref) ->
    ?MODULE ! ?ERX_FILE_MSG_CANCEL(self(), Ref),
    ok.

-doc """
What the sender holds: erx_file_sender_core:info/1, whose `dropped`
counts the replies that named no record in flight.
""".
-spec info() -> map().
info() ->
    gen_server:call(?MODULE, info).

-doc false.
-spec init(fun((pid()) -> erx_file_sender_core:domain())) -> {ok, #state{}}.
init(DomainOf) ->
    process_flag(async_dist, true),
    {ok, #state{core = erx_file_sender_core:new(?ERX_FILE_RECORDS), domain_of = DomainOf}}.

-doc false.
-spec handle_call(term(), gen_server:from(), #state{}) -> {reply, term(), #state{}}.
handle_call(info, _From, #state{core = Core} = State) ->
    {reply, erx_file_sender_core:info(Core), State}.

-doc false.
-spec handle_cast(term(), #state{}) -> {noreply, #state{}}.
handle_cast(_Request, State) ->
    {noreply, State}.

-doc false.
-spec handle_info(term(), #state{}) -> {noreply, #state{}}.
handle_info(?ERX_FILE_MSG_SEND(Caller, Ref, Owner, Record), State) when is_pid(Caller) ->
    {noreply, admit(Caller, Ref, Owner, Record, State)};
handle_info(?ERX_FILE_MSG_CANCEL(Caller, Ref), State) ->
    {noreply, step(fun(Core) -> erx_file_sender_core:cancel(Caller, Ref, Core) end, State)};
handle_info({erx_origin, Domain, ?ERX_FILE_MSG_REPLY(Tag, Reply)}, State) ->
    {noreply, step(fun(Core) -> erx_file_sender_core:reply(Domain, Tag, Reply, Core) end, State)};
handle_info({'DOWN', Monitor, process, Pid, _}, #state{monitors = Monitors} = State) ->
    case [Role || Role <- [caller, owner], maps:get({Role, Pid}, Monitors, none) =:= Monitor] of
        [Role] ->
            {noreply, step(fun(Core) -> erx_file_sender_core:down(Role, Pid, Core) end,
                           State#state{monitors = maps:remove({Role, Pid}, Monitors)})};
        [] ->
            {noreply, State}
    end;
handle_info(_Message, State) ->
    {noreply, State}.

%% A record the sender takes, one it can tag for an owner of another
%% domain, goes to the core; any other is refused at once. The sender's
%% own domain is asked at each record, as erx:owner/1 answers it then.
admit(Caller, Ref, Owner, Record, #state{domain_of = DomainOf} = State)
  when is_reference(Ref), is_pid(Owner), tuple_size(Record) >= 2, element(1, Record) =/= cancel ->
    Domain = DomainOf(Owner),
    case DomainOf(self()) of
        Domain ->
            refuse(Caller, Ref, State);
        _ ->
            step(fun(Core) -> erx_file_sender_core:submit(Caller, Ref, Domain, Owner, Record, Core) end, State)
    end;
admit(Caller, Ref, _Owner, _Record, State) ->
    refuse(Caller, Ref, State).

refuse(Caller, Ref, State) ->
    Caller ! ?ERX_FILE_MSG_ANSWER(Ref, {error, einval}),
    State.

%% One step of the core and its effects, in order.
step(Event, #state{core = Core} = State) ->
    {Effects, Core1} = Event(Core),
    lists:foldl(fun effect/2, State#state{core = Core1}, Effects).

effect({send, Owner, Record}, State) ->
    Owner ! ?ERX_FILE_MSG_RECORD(self(), Record),
    State;
effect({reply, Caller, Ref, Reply}, State) ->
    Caller ! ?ERX_FILE_MSG_ANSWER(Ref, Reply),
    State;
effect({monitor, Role, Pid}, #state{monitors = Monitors} = State) ->
    State#state{monitors = Monitors#{{Role, Pid} => erlang:monitor(process, Pid)}};
effect({demonitor, Role, Pid}, #state{monitors = Monitors} = State) ->
    erlang:demonitor(map_get({Role, Pid}, Monitors), [flush]),
    State#state{monitors = maps:remove({Role, Pid}, Monitors)}.
