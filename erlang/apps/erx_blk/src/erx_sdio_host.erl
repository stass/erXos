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
card interrupt out, the base clock found as EMMC2's start finds it
(erx_blk_sdhci:base_clock/2, the record's `clock` under a zero field, and
refused when neither gives one) with the controller's version, power, the
400 kHz identification clock in the divider mode that version gives, refused
when the mode cannot reach it, then erx_sdio_card's bring-up, each command
issued and polled within 1 s; at its end the controller's bus is set to the
card's width and its clock to the card's. An attach that stops logs the step,
the command by index for a command, its failure and the card clock it chose.
The client the attach names, the grantee's process the attachment's
proxy forwards (erx_sdio_proxy), becomes the one client, which hears the notices;
the process that made the call, that proxy, holds the attachment under a monitor,
with a fresh reference, and its end ends the attachment. The client's own attach
while attached replaces its attachment, telling the holder before to end unless it is the
caller; another client's attach while one lives answers busy. The answer names no
process: the client monitors the proxy, which ends with the host
(docs/design-wifi.md, "The host's end").

**A run** checks its list whole first (erx_sdio:check/2), against the
functions the card reported, the block sizes programmed and the controller's
largest block, and runs none of a list it refuses, answering
`{error, {Index, {refused, Why}}, []}`. It runs an admitted list in order,
each step's commands (erx_sdio:commands/2) polled through to their end
within 1 s of each issue, stopping at the first step that fails. A card error (R5's flags)
is that step's result and the attachment goes on; a controller error or a
missed deadline is a device error, after which every run answers
`{error, {0, needs_attach}, []}` until the next attach resets the
controller and the card.

**The card interrupt** is polled: while the client has rearmed, the host
reads `interrupt` every 1 ms between lists, as each command's wait does
within them, and the first poll that finds the card interrupt takes it out
of the status enable and sends the client `{erx_sdio, Ref, interrupt}` once;
a `rearm` step puts it back. The holder's end ends the attachment: the card
interrupt is masked and the reference forgotten.

A card that misbehaves ends nothing: each of its failures is a result, so
only a defect of the host ends it, and erx_sdio_sup restarts it. Once its
start has returned the host lives at least its hold, `sdio_host_hold_ms`,
whatever ends it but its supervisor's stop: a host that ends sooner waits
out the rest in terminate/2 (erx_driver_hold), so a defect met at every
attach restarts it at most once per hold.
""".

-behaviour(gen_server).

-export([start_link/1, attach/3, run/4]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, format_status/1]).

-export_type([step/0, result/0, detail/0]).

-include("generated/erx_abi.hrl").
-include("generated/erx_hw_sdhci.hrl").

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
%% The controller's largest block, 1,024 bytes, from the capabilities the design replaces
%% for the legacy controller (docs/design-wifi.md, "The legacy controller's record"), which
%% the record does not carry yet (docs/track).
-define(CONTROLLER_BLOCK_MAX, 1024).

-type function_number() :: 0..?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_FUNCTION_MAX.
-type address() :: 0..?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_ADDRESS_MAX.
-type step() :: {read, function_number(), address()} | {write, function_number(), address(), byte()}
              | {read, function_number(), address(), pos_integer(), incr | fixed}
              | {write, function_number(), address(), binary(), incr | fixed}
              | {block_size, function_number(), pos_integer()} | rearm.
-type result() :: byte() | binary() | ok.
-type detail() :: timeout | command_crc | data_crc | cmd_conflict | inhibit | {status, term()}.
-type failure() :: {device, detail()} | {card, [atom()]} | {refused, term()}.

%% The living attachment: its client, which hears the notices, its holder, the process whose
%% end ends it, the holder's monitor, the reference every run and
%% notice names, the block size last programmed per function, whether the card interrupt
%% is armed and whether a poll is due, and whether a device error left the controller
%% needing the next attach.
-record(client, {pid :: pid(), holder :: pid(), monitor :: reference(), ref :: reference(), functions :: 1..7,
                 sizes = #{} :: #{function_number() => pos_integer()}, armed = false :: boolean(),
                 due = false :: boolean(),
                 broken = false :: boolean()}).
-record(state, {regs :: erx_blk_sd_regs:regs(),
                platform_clock :: pos_integer() | undefined,  % the record's clock, if it has one
                started :: erx_driver_hold:started(),   % when the start returned, for the hold
                client = none :: none | #client{}}).

-doc "Starts the host for the legacy controller's record, an sdio sdhci record.".
-spec start_link(erx_device_record:spec()) -> {ok, pid()} | {error, term()}.
start_link(Record) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Record, []).

-doc """
Resets the controller and the card, brings the card up and makes Client its
one client, which the host sends its notices, and the caller the attachment's
holder, whose end ends it: the card's functions and I/O OCR and the attachment's
reference; no_card when nothing answers CMD5; busy while another client lives;
or the device error that ended the bring-up.
""".
-spec attach(gen_server:server_ref(), pid(), timeout()) ->
          {ok, #{ref := reference(), functions := 1..7, ocr := non_neg_integer()}}
          | {error, no_card | busy | {device, term()}}.
attach(Host, Client, Ms) ->
    gen_server:call(Host, {attach, Client}, Ms).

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
        {ok, Regs} -> {ok, #state{regs = Regs, platform_clock = maps:get(clock, Record, undefined),
                                  started = erx_driver_hold:started()}};
        {error, Reason} -> {stop, {open, Reason}}
    end.

handle_call({attach, Pid}, _From, #state{client = #client{pid = Other}} = S) when Other =/= Pid ->
    {reply, {error, busy}, S};
handle_call({attach, Pid}, {Holder, _Tag}, #state{regs = Regs, platform_clock = Clock} = S) when is_pid(Pid) ->
    Detached = replaced(Holder, S),
    case bring_up(Regs, Clock) of
        {ok, #{ocr := Ocr, functions := Functions}, Up} ->
            Ref = make_ref(),
            Client = #client{pid = Pid, holder = Holder, monitor = monitor(process, Holder), ref = Ref,
                             functions = Functions},
            {reply, {ok, #{ref => Ref, functions => Functions, ocr => Ocr}},
             Detached#state{regs = Up, client = Client}};
        {error, Reason, Down} ->
            {reply, {error, Reason}, Detached#state{regs = Down}}
    end;
handle_call({run, Ref, _Steps}, _From, #state{client = #client{ref = Ref, broken = true}} = S) ->
    {reply, {error, {0, needs_attach}, []}, S};
handle_call({run, Ref, Steps}, _From, #state{client = #client{ref = Ref, functions = Functions,
                                                             sizes = Sizes}} = S) ->
    case erx_sdio:check(Steps, #{functions => Functions, sizes => Sizes, largest => ?CONTROLLER_BLOCK_MAX}) of
        ok ->
            {Reply, Ran} = run_steps(Steps, 0, [], S),
            {reply, Reply, Ran};
        {error, {Index, Why}} ->
            {reply, {error, {Index, {refused, Why}}, []}, S}
    end;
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
%% (docs/design-wifi.md, "Security"), so the message in hand is shown by its kind alone and
%% the reason by its leading atom (erx_report:status/2). The state holds no client's bytes:
%% the register handle and the attachment's pid, references, function count and sizes.
format_status(Status) ->
    erx_report:status(Status, #{state => keep, message => fun erx_report:reason_name/1}).

%%% The attachment

%% The client's attach while attached replaces its attachment: the one before ends, and its
%% holder, the proxy that stood for it, is told so and ends too, unless the holder is the
%% caller itself. A notice, not an exit signal: a holder that is no proxy only receives it.
replaced(Holder, #state{client = #client{holder = Old}} = S) when Old =/= Holder ->
    Old ! {erx_sdio_replaced, self()},
    detach(S);
replaced(_Holder, S) ->
    detach(S).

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

%% The bring-up: the controller to the identification clock, then erx_sdio_card's
%% actions. A failure is {error, {Stage, Failure}, Regs}, Stage naming where it stopped,
%% and is logged with the card clock in force, since the answer to the client names only
%% the failure. Inside the bring-up a controller error stays {controller, Reason}, as the
%% controller raised it, until the stop line has printed it beside its name (detail/1).
bring_up(Regs, Clock) ->
    case identification(Regs, Clock) of
        {ok, Clocked, Base, Hz} ->
            %% The first action is always an issue, which names the stage before any failure.
            {{issue, _} = First, Card} = erx_sdio_card:new(),
            logged_stop(card(Clocked, Base, First, Card, none), Hz);
        {error, {Stage, Reason}} ->
            logged_stop({error, {Stage, {controller, Reason}}, Regs}, unset)
    end.

%% The reset for all, the base clock, power and the 400 kHz identification clock, each
%% a named step of the start (erx_step).
identification(Regs, Clock) ->
    maybe
        {ok, Reset} ?= erx_step:step(reset_all, erx_blk_sdhci:reset(Regs, reset_all)),
        {ok, Base} ?= erx_step:step(base_clock, logged_base_clock(Reset, Clock)),
        {ok, Powered} ?= erx_step:step(power, erx_blk_sdhci:power(erx_blk_sdhci:polled(Reset))),
        {ok, {Clocked, Hz}} ?= erx_step:step(identification_clock, identification_clock(Powered, Base)),
        {ok, Clocked, Base, Hz}
    end.

identification_clock(Regs, Base) ->
    case erx_blk_sdhci:clock(Regs, Base, ?DATA_TIMEOUT, ?IDENTIFICATION_HZ) of
        {ok, Clocked, Hz} -> {ok, {Clocked, Hz}};
        {error, _} = Error -> Error
    end.

%% The answer to the attach; a failure is logged first with its stage, its name, the
%% controller's error as raised where it is one, and the card clock the attach chose,
%% `unset` before the identification clock runs.
logged_stop({ok, _Card, _Regs} = Up, _Hz) ->
    Up;
logged_stop({error, {Stage, Stopped}, Regs}, Hz) ->
    {Failure, Raised} = case Stopped of
                            {controller, Reason} ->
                                {{device, detail(Reason)}, io_lib:format(" (controller: ~0p)", [Reason])};
                            Named ->
                                {Named, ""}
                        end,
    _ = erx_log:debug(["erx_sdio_host: attach stopped at ", stage_text(Stage),
                       io_lib:format(": ~0p~s, card clock ~s", [Failure, Raised, hz_text(Hz)])]),
    {error, Failure, Regs}.

%% A stage is a controller step or a command, by its index and erx_blk_write step.
stage_text({command, Index, Step}) -> io_lib:format("CMD~b ~0p", [Index, Step]);
stage_text(Stage) -> atom_to_list(Stage).

hz_text(unset) -> "unset";
hz_text(Hz) -> integer_to_list(Hz) ++ " Hz".

%% The base clock as EMMC2's start finds it (erx_blk_sdhci:base_clock/2), with Clock, the
%% record's, under a zero field, and the controller's version, which picks the divider's
%% mode; the answer is logged, since both are board facts (docs/design-wifi.md, F4).
logged_base_clock(Regs, Clock) ->
    Found = erx_blk_sdhci:base_clock(Regs, Clock),
    _ = erx_log:debug(["erx_sdio_host: base clock ",
                       io_lib:format("~0p, the record's clock ~0p (version: Host Controller 2.3.16's "
                                     "specification code, 1 for 2.00, 2 for 3.00)", [Found, Clock])]),
    Found.

%% erx_sdio_card's actions performed until it is done or fails, with Last the stage a
%% failure names: the command last issued, by its index and erx_blk_write step (none
%% only until the first issue), or bus_clock for the card's own clock at the end.
card(Regs, Base, {issue, Step}, Card, _Last) ->
    {ok, Plan} = erx_blk_write:sdio_plan(Step),
    #{word := Word} = erx_blk_write:sdio_command(Plan),
    Issuing = {command, ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_GET(Word), Step},
    {Event, _CardInterrupt, Issued} = erx_blk_sdhci:poll_issue(Regs, Plan, {?POLL_MS, ?SPIN_US}, ?STEP_MS),
    {Ready, Seen} = case event(Event) of
                        {answer, _} = Answer -> {{ok, Issued}, Answer};
                        Failed -> {lines_reset(Issued), Failed}
                    end,
    case Ready of
        {ok, Next} ->
            {Action, Stepped} = erx_sdio_card:step(Card, Seen),
            card(Next, Base, Action, Stepped, Issuing);
        {error, Reason} ->
            {error, {Issuing, {controller, Reason}}, Issued}
    end;
card(Regs, Base, {wait, Ms}, Card, Last) ->
    ok = timer:sleep(Ms),
    {Action, Stepped} = erx_sdio_card:step(Card, waited),
    card(Regs, Base, Action, Stepped, Last);
card(Regs, Base, {done, #{bus_width := Width, clock_hz := Hz} = Up}, _Card, _Last) ->
    Wide = case Width of
               4 -> erx_blk_sd_regs:write_field(Regs, control0, bus_4bit, 1);
               1 -> Regs
           end,
    case erx_blk_sdhci:clock(Wide, Base, ?DATA_TIMEOUT, Hz) of
        {ok, Clocked, Chosen} ->
            _ = erx_log:debug(io_lib:format("erx_sdio_host: card up, ~b-bit bus at ~b Hz", [Width, Chosen])),
            {ok, Up, Clocked};
        {error, Reason} ->
            {error, {bus_clock, {controller, Reason}}, Wide}
    end;
card(Regs, _Base, {fail, no_card}, _Card, Last) ->
    {error, {Last, no_card}, Regs};
card(Regs, _Base, {fail, {timeout, _Phase}}, _Card, Last) ->
    {error, {Last, {device, timeout}}, Regs};
card(Regs, _Base, {fail, {device, Reason}}, _Card, Last) ->
    {error, {Last, {controller, Reason}}, Regs};
card(Regs, _Base, {fail, Reason}, _Card, Last) ->
    {error, {Last, {device, {status, Reason}}}, Regs}.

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
    ok_result(commands(Write, S)).

ok_result({ok, _Result, S}) -> {ok, ok, S};
ok_result(Failed) -> Failed.

%% A checked step's commands, by the block sizes programmed, each run once the one before
%% it succeeded; the last one's result is the step's.
commands(Step, #state{client = #client{sizes = Sizes}} = S) ->
    {ok, Commands} = erx_sdio:commands(Step, Sizes),
    lists:foldl(fun(Command, {ok, _Result, Next}) -> command(Command, Next);
                   (_Command, Failed) -> Failed
                end, {ok, none, S}, Commands).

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
%% deadline are timeout; the command timeout and command CRC errors together are the
%% controller's CMD line conflict, the host driving CMD high and finding it low (SD Host
%% Controller 4.20, 2.2.19, p.84, Table 2-26, p.85), cmd_conflict; a CRC error is the
%% command's or the data's, command_crc before data_crc since the response precedes the
%% data; the inhibit is inhibit; any other is its status.
detail(timeout) -> timeout;
detail({deadline, _Awaited}) -> timeout;
detail({device, inhibit}) -> inhibit;
detail({interrupt, Names} = Status) ->
    Conflict = lists:member(command_timeout, Names) andalso lists:member(command_crc, Names),
    case [N || N <- [command_crc, data_crc], lists:member(N, Names)] of
        _ when Conflict -> cmd_conflict;
        [] -> {status, Status};
        [Crc | _] -> Crc
    end;
detail(Other) -> {status, Other}.
