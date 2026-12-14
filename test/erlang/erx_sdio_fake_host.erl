%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sdio_fake_host).
-moduledoc """
Test only: the stand-in SDIO host of the `virt` test image (docs/design-wifi.md,
"Verification"). `virt` has no SD controller with a card, so in the test image the
storage domain runs this process in the host's place, registered as `erx_sdio_host`, the
name the `sdio` facet looks up at each attach (erx_sdio:admit/3). The facet, the mint and
the attachment's proxy are the real ones; only the card and the controller are played,
by erx_sdio_fake_card's model, the card hosted mode's tests run over too.

It keeps the interface's protocol as erx_sdio_host states it (abi/services/sdio.txt):

* **An attach** leaves the card as it is, as the controller stand-in's reset for all
  does in hosted mode, so a firmware that has gone stays gone, and makes the named client the one client and the caller, the proxy,
  the holder whose end ends the attachment; it answers the card's functions and I/O OCR
  with a fresh reference. The client's own attach replaces its attachment, telling the
  holder before to end unless it is the caller; another client's attach answers busy.
* **A run** checks its list whole with the real erx_sdio:check/2 against the card's
  functions, the block sizes programmed and the controller's largest block, runs none of
  a list it refuses, and runs an admitted list in order, each step's commands from the
  real erx_sdio:commands/2, stopping at the first that fails. A card error (R5's flags)
  is the step's result; a card that answers nothing, a chip whose firmware has gone, is a
  device error, `{device, timeout}`, after which every run answers `needs_attach` until
  the next attach.
* **The card interrupt** is looked at while the client has rearmed, after each list and
  each firmware message, the only things that change the model's level, and the first
  look that finds it disarms and sends the client `{erx_sdio, Ref, interrupt}` once.

A message `{firmware, From, Message}` goes to the chip's firmware, as the controller
stand-in of the host's tests takes it, and its answer to From unless From is `none`.
""".

-behaviour(gen_server).

-export([start_link/1, start_link/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).

-include("generated/erx_abi.hrl").

%% The legacy controller's largest block, as erx_sdio_host states it for BCM2711's.
-define(CONTROLLER_BLOCK_MAX, 1024).

-record(client, {pid :: pid(), holder :: pid(), monitor :: reference(), ref :: reference(),
                 sizes = #{} :: #{non_neg_integer() => pos_integer()}, armed = false :: boolean(),
                 broken = false :: boolean()}).
-record(state, {card :: erx_sdio_fake_card:card() | hidden,
                client = none :: none | #client{}}).

-doc "Starts the stand-in host, registered as erx_sdio_host, over a card of Options.".
-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(Options) ->
    gen_server:start_link({local, erx_sdio_host}, ?MODULE, Options, []).

-doc "Starts the stand-in host unregistered, for a test that names it by its pid.".
-spec start_link(map(), unregistered) -> {ok, pid()} | {error, term()}.
start_link(Options, unregistered) ->
    gen_server:start_link(?MODULE, Options, []).

init(Options) ->
    {ok, #state{card = erx_sdio_fake_card:new(Options)}}.

handle_call({attach, Pid}, _From, #state{client = #client{pid = Other}} = S) when Other =/= Pid ->
    {reply, {error, busy}, S};
handle_call({attach, Pid}, {Holder, _Tag}, #state{card = Card} = S) when is_pid(Pid) ->
    Detached = replaced(Holder, S),
    R4 = erx_sdio_fake_card:r4(1, Card),
    Ref = make_ref(),
    Client = #client{pid = Pid, holder = Holder, monitor = monitor(process, Holder), ref = Ref},
    {reply, {ok, #{ref => Ref, functions => (R4 bsr 28) band 7, ocr => R4 band 16#FFFFFF}},
     Detached#state{client = Client}};
handle_call({run, Ref, _Steps}, _From, #state{client = #client{ref = Ref, broken = true}} = S) ->
    {reply, {error, {0, needs_attach}, []}, S};
handle_call({run, Ref, Steps}, _From, #state{card = #{functions := Functions},
                                             client = #client{ref = Ref, sizes = Sizes}} = S) ->
    case erx_sdio:check(Steps, #{functions => Functions, sizes => Sizes, largest => ?CONTROLLER_BLOCK_MAX}) of
        ok ->
            {Reply, Ran} = run_steps(Steps, 0, [], S),
            {reply, Reply, poll(Ran)};
        {error, {Index, Why}} ->
            {reply, {error, {Index, {refused, Why}}, []}, S}
    end;
handle_call({run, _Ref, _Steps}, _From, S) ->
    {reply, {error, stale}, S}.

handle_cast(_Cast, S) ->
    {noreply, S}.

handle_info({firmware, From, Message}, #state{card = Card} = S) ->
    {Answer, Next} = erx_sdio_fake_card:message(Message, Card),
    _ = [From ! {firmware, Answer} || From =/= none],
    {noreply, poll(S#state{card = Next})};
handle_info({'DOWN', MRef, process, _Pid, _Reason}, #state{client = #client{monitor = MRef}} = S) ->
    {noreply, detach(S)};
handle_info(_Stale, S) ->
    {noreply, S}.

%% A list's steps may carry key material (docs/design-wifi.md, "Security"), so a crash
%% report shows the message in hand by its kind alone, as erx_sdio_host's does, and the
%% state without the card, whose backplane, frames and firmware log hold the client's bytes.
format_status(#{state := S} = Status) ->
    erx_report:status(Status#{state := S#state{card = hidden}},
                      #{state => keep, message => fun erx_report:reason_name/1}).

%%% The attachment

replaced(Holder, #state{client = #client{holder = Old}} = S) when Old =/= Holder ->
    Old ! {erx_sdio_replaced, self()},
    detach(S);
replaced(_Holder, S) ->
    detach(S).

detach(#state{client = none} = S) ->
    S;
detach(#state{client = #client{monitor = MRef}} = S) ->
    true = demonitor(MRef, [flush]),
    S#state{client = none}.

%% The card-interrupt rule: while armed, a card interrupt disarms and is told once.
poll(#state{card = Card, client = #client{armed = true, pid = Pid, ref = Ref} = C} = S) ->
    case erx_sdio_fake_card:interrupt(Card) of
        true ->
            Pid ! {erx_sdio, Ref, interrupt},
            S#state{client = C#client{armed = false}};
        false ->
            S
    end;
poll(S) ->
    S.

%%% Transactions

run_steps([], _Index, Results, S) ->
    {{ok, lists:reverse(Results)}, S};
run_steps([Step | Rest], Index, Results, S) ->
    case step(Step, S) of
        {ok, Result, Next} ->
            run_steps(Rest, Index + 1, [Result | Results], Next);
        {error, Reason, #state{client = C} = Next} ->
            Broken = case Reason of
                         {device, _} -> Next#state{client = C#client{broken = true, armed = false}};
                         _ -> Next
                     end,
            {{error, {Index, Reason}, lists:reverse(Results)}, Broken}
    end.

step(rearm, #state{client = C} = S) ->
    {ok, ok, S#state{client = C#client{armed = true}}};
step({block_size, Fn, Size} = Step, S) ->
    case commands(Step, S) of
        {ok, _Byte, #state{client = #client{sizes = Sizes} = C} = Sized} ->
            {ok, ok, Sized#state{client = C#client{sizes = Sizes#{Fn => Size}}}};
        Failed ->
            Failed
    end;
step({read, _Fn, _Addr} = Step, S) ->
    commands(Step, S);
step({read, _Fn, _Addr, _Len, _Incr} = Step, S) ->
    commands(Step, S);
step(Write, S) ->
    case commands(Write, S) of
        {ok, _Result, Next} -> {ok, ok, Next};
        Failed -> Failed
    end.

%% A checked step's commands, each run once the one before it succeeded; the last one's
%% result is the step's.
commands(Step, #state{client = #client{sizes = Sizes}} = S) ->
    {ok, Commands} = erx_sdio:commands(Step, Sizes),
    lists:foldl(fun(Command, {ok, _Result, Next}) -> command(Command, Next);
                   (_Command, Failed) -> Failed
                end, {ok, none, S}, Commands).

%% One command of the SDIO table on the card: its R5's data byte, or a read's bytes; a card
%% error from R5's flags; or the device error of a card that answers nothing.
command(Command, #state{card = Card} = S) ->
    case erx_sdio_fake_card:gone(Card) of
        true -> {error, {device, timeout}, S};
        false -> answered(Command, Card, S)
    end.

answered({direct, read, Fn, Addr}, Card, S) ->
    {R5, Next} = erx_sdio_fake_card:direct(0, Fn, Addr, 0, Card),
    r5(R5, fun(Byte) -> Byte end, S#state{card = Next});
answered({direct, write, Fn, Addr, Byte}, Card, S) ->
    {R5, Next} = erx_sdio_fake_card:direct(1, Fn, Addr, Byte, Card),
    r5(R5, fun(Read) -> Read end, S#state{card = Next});
answered({extended, read, Fn, Addr, _Incr, Data}, Card, S) ->
    {Size, Count} = case Data of
                        {bytes, Len} -> {Len, 1};
                        {blocks, Block, Blocks} -> {Block, Blocks}
                    end,
    {R5, Read, Next} = erx_sdio_fake_card:read(Fn, Addr, Size, Count, Card),
    r5(R5, fun(_Byte) -> iolist_to_binary(Read) end, S#state{card = Next});
answered({extended, write, Fn, Addr, _Incr, Data}, Card, S) ->
    Blocks = case Data of
                 {bytes, Bytes} -> [Bytes];
                 {blocks, Size, Bytes} -> [binary:part(Bytes, At, Size) || At <- lists:seq(0, byte_size(Bytes) - 1, Size)]
             end,
    {R5, Started} = erx_sdio_fake_card:write(Fn, Addr, length(Blocks), Card),
    Next = lists:foldl(fun erx_sdio_fake_card:write_block/2, Started, Blocks),
    r5(R5, fun(Byte) -> Byte end, S#state{card = Next}).

r5(Word, Result, S) ->
    case erx_sdio_card:r5(Word) of
        {ok, Byte} -> {ok, Result(Byte), S};
        {error, {card, _Flags} = Card} -> {error, Card, S};
        {error, malformed} -> {error, {device, {status, malformed}}, S}
    end.
