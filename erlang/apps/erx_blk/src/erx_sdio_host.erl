%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sdio_host).
-moduledoc """
The SDIO host (docs/design-wifi.md, "The SDIO host in the storage domain"):
the legacy SD controller's process in the storage domain, registered as
erx_sdio_host, the one child of erx_sdio_sup. It drives the I/O card behind
the controller by programmed I/O for one client at a time, through
erx_blk_sdhci's effects, erx_blk_write's SDIO table and erx_sdio_card's
bring-up, and never lets the controller signal.

**The start** opens the record's device and nothing else, so no card can
make it fail or wait (docs/design-recovery.md, "Restarts are paced").

**An attach** is the full start, the one recovery path: the reset for all,
the signal enable `irpt_en` written zero and the status enable with the
card interrupt out, power, the 400 kHz identification clock, then
erx_sdio_card's bring-up, each command issued and polled within 1 s; at its
end the controller's bus is set to the card's width and its clock to the
card's. The caller becomes the one client, under a monitor, with a fresh
reference. Another client's attach while one lives answers busy.

**A run** takes a list of steps already checked whole by its caller and
runs them in order, each command polled through to its end within 1 s of
its issue, stopping at the first step that fails. A card error (R5's flags)
is that step's result and the attachment goes on; a controller error or a
missed deadline is a device error, after which every run answers
`{error, {0, needs_attach}, []}` until the next attach resets the
controller and the card.

**The card interrupt** is polled: while the client has rearmed, the host
reads `interrupt` every 1 ms between lists, as each command's wait does
within them, and the first poll that finds the card interrupt takes it out
of the status enable and sends the client `{erx_sdio, Ref, interrupt}` once;
a `rearm` step puts it back. The client's end ends the attachment: the card
interrupt is masked and the reference forgotten.

A card that misbehaves ends nothing: each of its failures is a result, so
only a defect of the host ends it, and erx_sdio_sup restarts it. Once its
start has returned the host lives at least its hold, `sdio_host_hold_ms`,
whatever ends it but its supervisor's stop: a host that ends sooner waits
out the rest in terminate/2 (erx_driver_hold), so a defect met at every
attach restarts it at most once per hold.
""".

-behaviour(gen_server).

-export([start_link/1, attach/2, run/4, mode/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, format_status/1]).

-export_type([step/0, result/0, detail/0]).

-include("generated/erx_abi.hrl").

%% Each command, a CMD53 with all its blocks, within 1 s of its issue, erx_blk_sd's
%% STEP_MS, which is also the most an SDIO register access may take (SDIO 6.2, p.40).
-define(STEP_MS, 1000).
%% The poll period of the card interrupt, and of each command's wait past its spin.
-define(POLL_MS, ?ERX_SDIO_POLL_MS).
-define(SPIN_US, ?ERX_SDIO_SPIN_US).
-define(HOLD_MS, ?ERX_SDIO_HOST_HOLD_MS).
-define(IDENTIFICATION_HZ, 400000).
%% The controller's data timeout at its longest, 2^27 card clocks: the host's deadline
%% ends a stuck transfer, so the counter only must not end one sooner.
-define(DATA_TIMEOUT, 14).
%% Function N's I/O block size, in its FBR at N00h + 10h and 11h, low byte first; function
%% 0's in the CCCR at 10h and 11h (SDIO Table 6-1, p.43; Table 6-3, p.53).
-define(BLOCK_SIZE_REG(Fn), (Fn * 16#100 + 16#10)).
-define(BYTE_MODE_MAX, 512).

-type step() :: {read, 0..7, 0..16#1FFFF} | {write, 0..7, 0..16#1FFFF, byte()}
              | {read, 0..7, 0..16#1FFFF, pos_integer(), incr | fixed}
              | {write, 0..7, 0..16#1FFFF, binary(), incr | fixed}
              | {block_size, 0..7, pos_integer()} | rearm.
-type result() :: byte() | binary() | ok.
-type detail() :: timeout | crc | inhibit | {status, term()}.
-type failure() :: {device, detail()} | {card, [atom()]} | {refused, term()}.

%% The living attachment: its client, the client's monitor, the reference every run and
%% notice names, the block size last programmed per function, whether the card interrupt
%% is armed and whether a poll is due, and whether a device error left the controller
%% needing the next attach.
-record(client, {pid :: pid(), monitor :: reference(), ref :: reference(),
                 sizes = #{} :: #{0..7 => pos_integer()}, armed = false :: boolean(),
                 due = false :: boolean(),
                 broken = false :: boolean()}).
-record(state, {regs :: erx_blk_sd_regs:regs(), base :: non_neg_integer(),
                started :: erx_driver_hold:started(),   % when the start returned, for the hold
                client = none :: none | #client{}}).

-doc "Starts the host for the legacy controller's record, an sdio sdhci record.".
-spec start_link(erx_device_record:spec()) -> {ok, pid()} | {error, term()}.
start_link(Record) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Record, []).

-doc """
Resets the controller and the card, brings the card up and makes the caller
its one client: the card's functions and I/O OCR and the attachment's
reference; no_card when nothing answers CMD5; busy while another client
lives; or the device error that ended the bring-up.
""".
-spec attach(gen_server:server_ref(), timeout()) ->
          {ok, #{ref := reference(), functions := 1..7, ocr := non_neg_integer()}}
          | {error, no_card | busy | {device, term()}}.
attach(Host, Ms) ->
    gen_server:call(Host, attach, Ms).

-doc """
Runs Steps on the attachment Ref names, one result per step; or the index of
the first step that failed, why, and the results before it; or stale when Ref
is not the living attachment's.
""".
-spec run(gen_server:server_ref(), reference(), [step()], timeout()) ->
          {ok, [result()]} | {error, {non_neg_integer(), failure() | needs_attach}, [result()]}
          | {error, stale}.
run(Host, Ref, Steps, Ms) ->
    gen_server:call(Host, {run, Ref, Steps}, Ms).

init(Record) ->
    case erx_blk_sd_regs:open(Record) of
        {ok, Regs} -> {ok, #state{regs = Regs, base = maps:get(clock, Record, 0),
                                  started = erx_driver_hold:started()}};
        {error, Reason} -> {stop, {open, Reason}}
    end.

handle_call(attach, {Pid, _Tag}, #state{client = #client{pid = Other}} = S) when Other =/= Pid ->
    {reply, {error, busy}, S};
handle_call(attach, {Pid, _Tag}, #state{regs = Regs, base = Base} = S) ->
    Detached = detach(S),
    case bring_up(Regs, Base) of
        {ok, #{ocr := Ocr, functions := Functions}, Up} ->
            Ref = make_ref(),
            Client = #client{pid = Pid, monitor = monitor(process, Pid), ref = Ref},
            {reply, {ok, #{ref => Ref, functions => Functions, ocr => Ocr}},
             Detached#state{regs = Up, client = Client}};
        {error, Reason, Down} ->
            {reply, {error, Reason}, Detached#state{regs = Down}}
    end;
handle_call({run, Ref, _Steps}, _From, #state{client = #client{ref = Ref, broken = true}} = S) ->
    {reply, {error, {0, needs_attach}, []}, S};
handle_call({run, Ref, Steps}, _From, #state{client = #client{ref = Ref}} = S) ->
    {Reply, Ran} = run_steps(Steps, 0, [], S),
    {reply, Reply, Ran};
handle_call({run, _Ref, _Steps}, _From, S) ->
    {reply, {error, stale}, S}.

handle_cast(_Cast, S) ->
    {noreply, S}.

handle_info({poll, Ref}, #state{client = #client{ref = Ref, armed = false} = C} = S) ->
    {noreply, S#state{client = C#client{due = false}}};
handle_info({poll, Ref}, #state{regs = Regs, client = #client{ref = Ref} = C} = S) ->
    {_Events, Card, Polled} = erx_blk_sdhci:poll(Regs),
    {noreply, card_interrupt(Card, S#state{regs = Polled, client = C#client{due = false}})};
handle_info({'DOWN', MRef, process, _Pid, _Reason}, #state{client = #client{monitor = MRef}} = S) ->
    {noreply, detach(S)};
handle_info(_Stale, S) ->
    {noreply, S}.

%% A host that ends sooner than its hold, but by its supervisor's stop, which kills it,
%% waits out the rest (docs/design-recovery.md, "Restarts are paced").
terminate(_Reason, #state{started = Started}) ->
    erx_driver_hold:wait(Started, ?HOLD_MS).

%% A crash report shows no client's bytes: a list's steps may carry key material
%% (docs/design-wifi.md, "Security"), so the message in hand is shown by its kind alone.
format_status(Status) ->
    maps:map(fun(message, {run, _Ref, Steps}) when is_list(Steps) -> {run, length(Steps)};
                (message, _Other) -> message;
                (_Key, Value) -> Value
             end, Status).

%%% The attachment

%% The attachment ended: the card interrupt masked and the client forgotten.
detach(#state{client = none} = S) ->
    S;
detach(#state{regs = Regs, client = #client{monitor = MRef}} = S) ->
    true = demonitor(MRef, [flush]),
    S#state{regs = erx_blk_sdhci:mask(Regs, false), client = none}.

%% The card-interrupt rule for one poll's word: a card interrupt found while armed is
%% masked and told once; while armed and not found, the next poll is due in 1 ms, unless
%% one is due already. A poll names its attachment, so one left from an ended attachment
%% is dropped.
card_interrupt(true, #state{regs = Regs, client = #client{armed = true, pid = Pid, ref = Ref} = C} = S) ->
    Pid ! {erx_sdio, Ref, interrupt},
    S#state{regs = erx_blk_sdhci:mask(Regs, false), client = C#client{armed = false}};
card_interrupt(_Card, #state{client = #client{armed = true, due = false, ref = Ref} = C} = S) ->
    erlang:send_after(?POLL_MS, self(), {poll, Ref}),
    S#state{client = C#client{due = true}};
card_interrupt(_Card, S) ->
    S.

%%% The bring-up

bring_up(Regs, Base) ->
    maybe
        {ok, Reset} ?= erx_blk_sdhci:reset(Regs, reset_all),
        {ok, Powered} ?= erx_blk_sdhci:power(erx_blk_sdhci:polled(Reset)),
        {ok, Clocked, _Hz} ?= erx_blk_sdhci:clock(Powered, Base, ?DATA_TIMEOUT, ?IDENTIFICATION_HZ),
        {Action, Card} = erx_sdio_card:new(),
        card(Clocked, Base, Action, Card)
    else
        {error, Reason} -> {error, {device, detail(Reason)}, Regs}
    end.

%% erx_sdio_card's actions performed until it is done or fails.
card(Regs, Base, {issue, Step}, Card) ->
    {ok, Plan} = erx_blk_write:sdio_plan(Step),
    {Event, _CardInterrupt, Issued} = erx_blk_sdhci:poll_issue(Regs, Plan, {?POLL_MS, ?SPIN_US}, ?STEP_MS),
    {Ready, Seen} = case event(Event) of
                        {answer, _} = Answer -> {{ok, Issued}, Answer};
                        Failed -> {lines_reset(Issued), Failed}
                    end,
    case Ready of
        {ok, Next} ->
            {Action, Stepped} = erx_sdio_card:step(Card, Seen),
            card(Next, Base, Action, Stepped);
        {error, Reason} ->
            {error, {device, detail(Reason)}, Issued}
    end;
card(Regs, Base, {wait, Ms}, Card) ->
    ok = timer:sleep(Ms),
    {Action, Stepped} = erx_sdio_card:step(Card, waited),
    card(Regs, Base, Action, Stepped);
card(Regs, Base, {done, #{bus_width := Width, clock_hz := Hz} = Up}, _Card) ->
    Wide = case Width of
               4 -> erx_blk_sd_regs:write_field(Regs, control0, bus_4bit, 1);
               1 -> Regs
           end,
    case erx_blk_sdhci:clock(Wide, Base, ?DATA_TIMEOUT, Hz) of
        {ok, Clocked, _Hz} -> {ok, Up, Clocked};
        {error, Reason} -> {error, {device, detail(Reason)}, Wide}
    end;
card(Regs, _Base, {fail, no_card}, _Card) ->
    {error, no_card, Regs};
card(Regs, _Base, {fail, {timeout, _Phase}}, _Card) ->
    {error, {device, timeout}, Regs};
card(Regs, _Base, {fail, {device, Reason}}, _Card) ->
    {error, {device, detail(Reason)}, Regs};
card(Regs, _Base, {fail, Reason}, _Card) ->
    {error, {device, {status, Reason}}, Regs}.

%% A failed command leaves the command and data lines for their resets before the next
%% (Host Controller 3.10.1, p.184-186), command line first, as
%% erx_blk_sd does (docs/design-storage.md, "The SD host controller"); the bring-up goes on past the I/O reset's failure.
lines_reset(Regs) ->
    maybe
        {ok, Cmd} ?= erx_blk_sdhci:reset(Regs, reset_cmd),
        erx_blk_sdhci:reset(Cmd, reset_data)
    end.

%% A finished command as erx_sdio_card takes it: the controller's command timeout is the
%% card's silence; a missed deadline, a controller that ended nothing, is a device error.
event({response, Word}) -> {answer, Word};
event(timeout) -> timeout;
event({error, Reason}) -> {error, Reason}.

%%% Transactions

run_steps([], _Index, Results, S) ->
    {{ok, lists:reverse(Results)}, S};
run_steps([Step | Rest], Index, Results, S) ->
    case step(Step, S) of
        {ok, Result, Next} ->
            run_steps(Rest, Index + 1, [Result | Results], Next);
        {error, Reason, Next} ->
            {{error, {Index, Reason}, lists:reverse(Results)}, broken(Reason, Next)}
    end.

%% A device error leaves the controller for the next attach, its card interrupt masked.
broken({device, _Detail}, #state{regs = Regs, client = C} = S) ->
    S#state{regs = erx_blk_sdhci:mask(Regs, false), client = C#client{broken = true, armed = false}};
broken(_Reason, S) -> S.

step(rearm, #state{regs = Regs, client = C} = S) ->
    Rearmed = S#state{regs = erx_blk_sdhci:mask(Regs, true), client = C#client{armed = true}},
    {ok, ok, card_interrupt(false, Rearmed)};
step({block_size, Fn, Size}, S) ->
    maybe
        {ok, _, Low} ?= command({direct, write, 0, ?BLOCK_SIZE_REG(Fn), Size band 16#FF}, S),
        {ok, _, High} ?= command({direct, write, 0, ?BLOCK_SIZE_REG(Fn) + 1, Size bsr 8}, Low),
        #state{client = #client{sizes = Sizes} = C} = High,
        {ok, ok, High#state{client = C#client{sizes = Sizes#{Fn => Size}}}}
    end;
step({read, Fn, Addr}, S) ->
    command({direct, read, Fn, Addr}, S);
step({write, Fn, Addr, Byte}, S) ->
    ok_result(command({direct, write, Fn, Addr, Byte}, S));
step({read, Fn, Addr, Len, Incr}, S) ->
    case function_mode(Fn, Len, S) of
        bytes -> command({extended, read, Fn, Addr, Incr, {bytes, Len}}, S);
        {blocks, _Size, _Count} = Blocks -> command({extended, read, Fn, Addr, Incr, Blocks}, S);
        refused -> {error, {refused, {length, Len}}, S}
    end;
step({write, Fn, Addr, Bytes, Incr}, S) ->
    case function_mode(Fn, byte_size(Bytes), S) of
        bytes -> ok_result(command({extended, write, Fn, Addr, Incr, {bytes, Bytes}}, S));
        {blocks, Size, _Count} -> ok_result(command({extended, write, Fn, Addr, Incr, {blocks, Size, Bytes}}, S));
        refused -> {error, {refused, {length, byte_size(Bytes)}}, S}
    end.

ok_result({ok, _Byte, S}) -> {ok, ok, S};
ok_result(Failed) -> Failed.

%% The mode of a CMD53 of Len bytes on function Fn, by the block size last programmed.
function_mode(Fn, Len, #state{client = #client{sizes = Sizes}}) ->
    mode(Len, maps:get(Fn, Sizes, none)).

-doc """
How a CMD53 moves Len bytes on a function whose programmed block size is Size,
or none when no block size was programmed: in byte mode when Len fits both
the wire's 512 bytes and Size, else in block mode as whole blocks of Size;
refused when neither holds. The one decision, which the host's run and the
`sdio` request decoder's whole-list check both make, so a list the check
admits never stops at a step's mode.
""".
-spec mode(pos_integer(), pos_integer() | none) -> bytes | {blocks, pos_integer(), pos_integer()} | refused.
mode(Len, none) when Len =< ?BYTE_MODE_MAX -> bytes;
mode(Len, Size) when is_integer(Size), Len =< Size, Len =< ?BYTE_MODE_MAX -> bytes;
mode(Len, Size) when is_integer(Size), Len rem Size =:= 0 -> {blocks, Size, Len div Size};
mode(_Len, _Size) -> refused.

%% One command of the SDIO table, polled through to its end: its R5's data byte, or a
%% read's bytes; a card error from R5's flags; or the device error that ended it. A poll
%% that found the card interrupt goes to the card-interrupt rule.
command(Step, #state{regs = Regs} = S) ->
    case erx_blk_write:sdio_plan(Step) of
        {ok, Plan} ->
            {Event, Card, Issued} = erx_blk_sdhci:poll_issue(Regs, Plan, {?POLL_MS, ?SPIN_US}, ?STEP_MS),
            Next = card_noticed(Card, S#state{regs = Issued}),
            result(Event, Next);
        {error, Refused} ->
            {error, {refused, Refused}, S}
    end.

card_noticed(true, #state{client = #client{armed = true}} = S) -> card_interrupt(true, S);
card_noticed(_Card, S) -> S.

result({response, Word}, S) -> r5(Word, fun(Byte) -> Byte end, S);
result({data, Word, Bytes}, S) -> r5(Word, fun(_Byte) -> Bytes end, S);
result(Failed, S) -> {error, {device, detail(failure(Failed))}, S}.

r5(Word, Result, S) ->
    case erx_sdio_card:r5(Word) of
        {ok, Byte} -> {ok, Result(Byte), S};
        {error, {card, _Flags} = Card} -> {error, Card, S};
        {error, malformed} -> {error, {device, {status, malformed}}, S}
    end.

failure({error, Reason}) -> Reason;
failure(Other) -> Other.

%% A controller error as the interface names it: the command timeout and a missed
%% deadline are timeout, a CRC error crc, the inhibit inhibit; any other is its status.
detail(timeout) -> timeout;
detail({deadline, _Awaited}) -> timeout;
detail({device, inhibit}) -> inhibit;
detail({interrupt, Names} = Status) ->
    case [N || N <- Names, N =:= command_crc orelse N =:= data_crc] of
        [] -> {status, Status};
        _ -> crc
    end;
detail(Other) -> {status, Other}.
