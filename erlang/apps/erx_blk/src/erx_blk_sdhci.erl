%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_blk_sdhci).
-moduledoc """
The SD host controller's effects that both processes driving the board's
two SDHCI controllers share, so neither keeps a copy: EMMC2's SD device
process (erx_blk_sd, docs/design-storage.md, "The SD host controller")
and the legacy controller's SDIO host (docs/design-wifi.md, "One controller
core"). It knows the controller and no card: the software resets, power, the
card clock, the interrupt enables, DAT0's release, one delivery of the
`interrupt` word or one poll of it, and one command's issue and wait. erx_blk_sd's request
path issues and moves its transfer's blocks itself. The decisions are
erx_blk_sd_host's, the commands erx_blk_write's, and every register write but
`data`'s goes through the erx_blk_sd_regs handle, spaced; the caller keeps the
handle each call returns.

A command is issued from erx_blk_write's table of the handle's kind, the SD
table on a block record's handle and the SDIO table on an sdio record's, so
the caller names the plan and never the table. Its wait takes the `interrupt`
words of the controller's line, `{line, Irq, Line}`, for EMMC2, or of a poll,
`{poll, PollMs}`, for the SDIO host, whose controller never signals
(docs/design-wifi.md, "Transactions and the card interrupt are polled"): each
word goes whole to
erx_blk_sd_host's command wait, whose actions read the response, read each
block from `data` and feed each block of a write, until the wait is done,
fails, or the deadline passes.
""".

-export([reset/2, power/1, base_clock/2, clock/4, enable/1, polled/1, mask/2, dat0/2, service/2, poll/1, issue/4,
         poll_issue/4]).

-export_type([delivery/0, event/0]).

-include("generated/erx_hw_sdhci.hrl").

%% The bounds of the controller's own steps (Host Controller 3.2.1, p.153-154): a reset
%% 100 ms, the internal clock 150 ms, bus power 1 ms.
-define(RESET_MS, 100).
-define(CLOCK_STABLE_MS, 150).
-define(POWER_WAIT_MS, 1).
%% The BCM2711's floor on the card clock (facts record, "Quirks of the BCM2711 integration").
-define(CLOCK_FLOOR_HZ, 200000).

%% How a command's interrupt words arrive: the controller's line, attached as Irq, whose
%% deliveries are {erx_irq, Dev, Line}; or a poll of `interrupt`, again at once after a
%% poll that found nothing while less than SpinUs microseconds have passed since the
%% issue or the last poll that found events, and PollMs later past that.
-type delivery() :: {line, erx_irq_line:handle(), non_neg_integer()}
                  | {poll, pos_integer(), non_neg_integer()}.

%% A finished command: its response, or a read's response and bytes, or the wait's failure
%% (timeout, a command the card did not answer, or another of erx_blk_sd_host's), or
%% why the issue or an action failed.
-type event() :: {response, term()} | {data, term(), binary()} | {error, term()} | timeout | atom().

-doc """
A software reset, reset_all, reset_cmd or reset_data in control1: set, then
polled until it clears, for at most 100 ms.
""".
-spec reset(erx_blk_sd_regs:regs(), reset_all | reset_cmd | reset_data) ->
          {ok, erx_blk_sd_regs:regs()} | {error, {atom(), not_cleared}}.
reset(Regs, Field) ->
    Set = erx_blk_sd_regs:write_field(Regs, control1, Field, 1),
    Dev = erx_blk_sd_regs:device(Regs),
    case poll(fun() -> erx_device:read_field(Dev, control1, Field) =:= 0 end, ?RESET_MS) of
        ok -> {ok, Set};
        timeout -> {error, {Field, not_cleared}}
    end.

-doc """
`control0` cleared; the card-detect test bits, the level before the selection so
that no write selects a level of no card, so the controller takes the card as
inserted whatever its card-detect input shows; then 3.3 V, bus power on and read
back, 1 ms (the bus stays 1 bit wide from the reset). The test bits come first
because a controller that sees no card clears bus power (Host Controller 2.2.12,
p.63).
""".
-spec power(erx_blk_sd_regs:regs()) -> {ok, erx_blk_sd_regs:regs()} | {error, {power, off}}.
power(Regs) ->
    Cleared = erx_blk_sd_regs:write(Regs, control0, 0),
    Level = erx_blk_sd_regs:write_field(Cleared, control0, card_det, 1),
    Inserted = erx_blk_sd_regs:write_field(Level, control0, force_card, 1),
    Voltage = erx_blk_sd_regs:write_field(Inserted, control0, voltage, ?ERX_HW_SDHCI_CONTROL0_VOLTAGE_V330),
    On = erx_blk_sd_regs:write_field(Voltage, control0, power_on, 1),
    case erx_device:read_field(erx_blk_sd_regs:device(Regs), control0, power_on) of
        1 ->
            ok = timer:sleep(?POWER_WAIT_MS),
            {ok, On};
        _ ->
            {error, {power, off}}
    end.

-doc """
The controller's base clock, found the one way both processes find it
(docs/design-storage.md, "The controller's clock"): its rate from
`capabilities` as the controller holds it after the reset for all, decided by
erx_blk_sd_host:base_clock/2 with Platform, the `clock` of the controller's
entry in the platform record, which counts only where the word's field is zero;
and the specification version of `slotisr_ver`, which picks the divider's mode
(erx_blk_sd_host:divider/2).
""".
-spec base_clock(erx_blk_sd_regs:regs(), pos_integer() | undefined) ->
          {ok, erx_blk_sd_host:base()} | {error, no_base_clock | {version, malformed}}.
base_clock(Regs, Platform) ->
    Dev = erx_blk_sd_regs:device(Regs),
    maybe
        {ok, Hz} ?= erx_blk_sd_host:base_clock(erx_device:read(Dev, capabilities), Platform),
        {ok, Version} ?= erx_blk_sd_host:spec_version(erx_device:read(Dev, slotisr_ver)),
        {ok, #{hz => Hz, version => Version}}
    end.

-doc """
A clock change to Target hertz from the base clock Base (docs/design-storage.md,
"The controller's clock"): the card clock stopped, the divider, the internal
clock enabled and the data timeout counter Timeout in one word, the internal
clock awaited stable, the card clock started. The answer carries the rate the
divider gives, which is never above Target nor below the BCM2711's floor.
""".
-spec clock(erx_blk_sd_regs:regs(), erx_blk_sd_host:base(), 0..14, pos_integer()) ->
          {ok, erx_blk_sd_regs:regs(), pos_integer()} | {error, {clock, term()}}.
clock(Regs, #{hz := BaseHz} = Base, Timeout, Target) ->
    maybe
        {ok, Divisor, Bits} ?= case erx_blk_sd_host:divider(Base, Target) of
                                   {ok, D, B} -> {ok, D, B};
                                   {error, Reason} -> {error, {clock, Reason}}
                               end,
        Hz = BaseHz div Divisor,
        ok ?= above_floor(Hz),
        Stopped = erx_blk_sd_regs:write_field(Regs, control1, clock_card_en, 0),
        Word = Bits bor ?ERX_HW_SDHCI_CONTROL1_CLOCK_INT_EN_PUT(1)
            bor ?ERX_HW_SDHCI_CONTROL1_TIMEOUT_PUT(Timeout),
        Divided = erx_blk_sd_regs:write(Stopped, control1, Word),
        Dev = erx_blk_sd_regs:device(Regs),
        ok ?= case poll(fun() -> erx_device:read_field(Dev, control1, clock_int_stable) =:= 1 end,
                        ?CLOCK_STABLE_MS) of
                  ok -> ok;
                  timeout -> {error, {clock, unstable}}
              end,
        {ok, erx_blk_sd_regs:write_field(Divided, control1, clock_card_en, 1), Hz}
    end.

above_floor(Hz) when Hz >= ?CLOCK_FLOOR_HZ -> ok;
above_floor(Hz) -> {error, {clock, {below_floor, Hz}}}.

-doc """
One mask of every status a command or a transfer acts on, to both status and
signal enable: EMMC2's process only, since the SDIO host keeps the signal
enable zero (docs/design-wifi.md, "Transactions and the card interrupt are polled").
""".
-spec enable(erx_blk_sd_regs:regs()) -> erx_blk_sd_regs:regs().
enable(Regs) ->
    Mask = erx_blk_sd_regs:write(Regs, irpt_mask, erx_blk_sd_host:enable_mask()),
    erx_blk_sd_regs:write(Mask, irpt_en, erx_blk_sd_host:enable_mask()).

-doc """
The enables of a controller that never signals, the SDIO host's at every
attach (docs/design-wifi.md, "Transactions and the card interrupt are
polled"): the signal enable zero, so no status reaches the line, and the
status enable as mask/2 with the card interrupt out.
""".
-spec polled(erx_blk_sd_regs:regs()) -> erx_blk_sd_regs:regs().
polled(Regs) ->
    mask(erx_blk_sd_regs:write(Regs, irpt_en, 0), false).

-doc """
The status enable alone, `irpt_mask`: every status enable/1 enables, and the
card interrupt only when Armed, so a status poll sees the card's level only
between its client's rearm and the poll that finds it. The signal enable is
not written.
""".
-spec mask(erx_blk_sd_regs:regs(), boolean()) -> erx_blk_sd_regs:regs().
mask(Regs, Armed) ->
    Card = case Armed of
               true -> ?ERX_HW_SDHCI_IRPT_MASK_CARD_INT_MASK;
               false -> 0
           end,
    erx_blk_sd_regs:write(Regs, irpt_mask, erx_blk_sd_host:enable_mask() bor Card).

-doc "Polls `present` until DAT0 is high, for at most Ms milliseconds.".
-spec dat0(erx_blk_sd_regs:regs(), non_neg_integer()) -> ok | timeout.
dat0(Regs, Ms) ->
    Dev = erx_blk_sd_regs:device(Regs),
    poll(fun() -> erx_blk_sd_host:dat0_high(erx_device:read(Dev, present)) end, Ms).

-doc """
One delivery of the line Irq: the `interrupt` word read once; no events for a
word that is not this controller's; otherwise its one-to-clear bits written
back, then the line answered, then its events.
""".
-spec service(erx_blk_sd_regs:regs(), erx_irq_line:handle()) ->
          {[erx_blk_sd_host:interrupt_event()], erx_blk_sd_regs:regs()}.
service(Regs, Irq) ->
    Word = erx_device:read(erx_blk_sd_regs:device(Regs), interrupt),
    case erx_blk_sd_host:decode(Word) of
        none ->
            ok = erx_irq_line:ack(Irq),
            {[], Regs};
        Events ->
            Cleared = erx_blk_sd_regs:write(Regs, interrupt, Word band erx_blk_sd_host:ack_mask()),
            ok = erx_irq_line:ack(Irq),
            {Events, Cleared}
    end.

-doc """
One poll of a controller that never signals: the `interrupt` word read once,
its one-to-clear bits, if any, written back, and its events; and whether the
word carries the card interrupt, which follows the card's level, is not
written back and is no event. A word of all ones is not this controller's:
no events and no card interrupt.
""".
-spec poll(erx_blk_sd_regs:regs()) -> {[erx_blk_sd_host:interrupt_event()], boolean(), erx_blk_sd_regs:regs()}.
poll(Regs) ->
    Word = erx_device:read(erx_blk_sd_regs:device(Regs), interrupt),
    Card = Word =/= 16#FFFFFFFF andalso Word band ?ERX_HW_SDHCI_INTERRUPT_CARD_INT_MASK =/= 0,
    case erx_blk_sd_host:decode(Word) of
        none ->
            {[], false, Regs};
        Events ->
            Cleared = case Word band erx_blk_sd_host:ack_mask() of
                          0 -> Regs;
                          Bits -> erx_blk_sd_regs:write(Regs, interrupt, Bits)
                      end,
            {Events, Card, Cleared}
    end.

-doc """
Issues Plan, a plan of erx_blk_write's table for the handle's kind, and waits
for its answer within Ms milliseconds of the issue: erx_blk_sd_host's wait for
the command takes each delivery's word, and its actions read the response at
command complete, append each block from `data` at buffer read ready and feed
the plan's next block at buffer write ready. Every event a word carries goes to
the command whose issue preceded it; the issue clears what an earlier command
left in `interrupt`. The answer is a read's response and bytes, or the response.
""".
-spec issue(erx_blk_sd_regs:regs(), term(), delivery(), non_neg_integer()) -> {event(), erx_blk_sd_regs:regs()}.
issue(Regs, Plan, {line, _Irq, _Line} = Delivery, Ms) ->
    {Event, _Card, Next} = run(Regs, Plan, Delivery, Ms),
    {Event, Next}.

-doc """
issue/4 on a controller that never signals: the wait takes a poll of
`interrupt` at once after the issue, and after each poll that found nothing
another at once while less than SpinUs microseconds have passed since the
issue or the last poll that found events, else PollMs later, until the
command ends or Ms pass. The answer also says whether any poll found the
card interrupt, which goes to the caller's card-interrupt rule.
""".
-spec poll_issue(erx_blk_sd_regs:regs(), term(), {pos_integer(), non_neg_integer()}, non_neg_integer()) ->
          {event(), boolean(), erx_blk_sd_regs:regs()}.
poll_issue(Regs, Plan, {PollMs, SpinUs}, Ms) ->
    run(Regs, Plan, {poll, PollMs, SpinUs}, Ms).

run(Regs, Plan, Delivery, Ms) ->
    Deadline = now_ms() + Ms,
    {Issue, Shape, Feed} = table(erx_blk_sd_regs:kind(Regs)),
    maybe
        {ok, Issued} ?= Issue(Regs, Plan),
        Command = {Plan, Shape(Plan), Feed},
        await(Issued, waiting(Delivery), Command, erx_blk_sd_host:command(Shape(Plan)),
              #{bytes => <<>>, fed => 0, card => false}, Deadline)
    else
        {error, Reason} -> {{error, Reason}, false, Regs}
    end.

%% erx_blk_write's table for a handle's kind: its issue, its shape and its feed.
table(sd) -> {fun erx_blk_write:sd_issue/2, fun erx_blk_write:sd_shape/1, fun erx_blk_write:sd_feed/3};
table(sdio) -> {fun erx_blk_write:sdio_issue/2, fun erx_blk_write:sdio_shape/1, fun erx_blk_write:sdio_feed/3}.

%% The command's wait, Wait, given each word until it is done or fails, or Deadline
%% passes; a run of words that move no track (no events, or only ignored ones) cannot hold
%% the wait past it. Got holds what the actions read so far, the response and the bytes,
%% how many blocks were fed, and whether a word carried the card interrupt.
await(Regs, Delivery, Command, Wait, #{card := Card} = Got, Deadline) ->
    case now_ms() < Deadline andalso word(Regs, Delivery, Deadline) of
        {Events, CardNow, Serviced} ->
            Seen = Got#{card := Card orelse CardNow},
            case erx_blk_sd_host:command_step(Wait, Events) of
                {fail, Event} ->
                    {Event, Card orelse CardNow, Serviced};
                Step ->
                    {Actions, Next} = case Step of
                                          {continue, A, N} -> {A, N};
                                          {done, A} -> {A, done}
                                      end,
                    case act(Serviced, Command, Actions, Seen) of
                        {error, _} = Failed -> {Failed, Card orelse CardNow, Serviced};
                        {ok, Read} when Next =:= done -> {answer(Command, Read), Card orelse CardNow, Serviced};
                        {ok, Read} -> await(Serviced, moved(Delivery, Events), Command, Next, Read, Deadline)
                    end
            end;
        _Passed ->
            {{error, {deadline, erx_blk_sd_host:awaited(Wait)}}, Card, Regs}
    end.

%% The next word's events, whether it carries the card interrupt, and the handle; or
%% deadline when the line delivers nothing before Deadline.
word(Regs, {line, Irq, Line}, Deadline) ->
    Dev = erx_blk_sd_regs:device(Regs),
    receive
        {erx_irq, Dev, Line} ->
            {Events, Serviced} = service(Regs, Irq),
            {Events, false, Serviced}
    after max(0, Deadline - now_ms()) ->
        deadline
    end;
word(Regs, {poll, PollMs, SpinUs, Since}, Deadline) ->
    case poll(Regs) of
        {[], Card, Polled} ->
            ok = back_off(now_us() - Since < SpinUs, PollMs, Deadline),
            {[], Card, Polled};
        Polled ->
            Polled
    end.

%% After a poll that found nothing: within the spin the next poll is at once, past it
%% PollMs later, or at the deadline if that is sooner.
back_off(true, _PollMs, _Deadline) -> ok;
back_off(false, PollMs, Deadline) -> timer:sleep(max(0, min(PollMs, Deadline - now_ms()))).

%% The delivery as the wait carries it: a poll's spin counts from the issue.
waiting({poll, PollMs, SpinUs}) -> {poll, PollMs, SpinUs, now_us()};
waiting(Line) -> Line.

%% A poll that found events starts the spin again: the command moved, and its next event,
%% a block's or the end, is due within the spin on a card that keeps pace.
moved({poll, PollMs, SpinUs, _Since}, [_ | _]) -> {poll, PollMs, SpinUs, now_us()};
moved(Delivery, _Events) -> Delivery.

%% The wait's actions in order, each adding what it read to Got.
act(Regs, Command, Actions, Got) ->
    lists:foldl(fun(Action, {ok, G}) -> act_one(Regs, Command, Action, G);
                   (_Action, Failed) -> Failed
                end, {ok, Got}, Actions).

act_one(Regs, {_Plan, #{response := Response}, _Feed}, read_response, Got) ->
    {ok, Got#{response => response(erx_blk_sd_regs:device(Regs), Response)}};
act_one(Regs, {_Plan, #{data := {read, Size, _Count}}, _Feed}, read_block, #{bytes := Bytes} = Got) ->
    {ok, Got#{bytes := append_block(erx_blk_sd_regs:device(Regs), Size, Bytes)}};
act_one(Regs, {Plan, _Shape, Feed}, write_block, #{fed := Fed} = Got) ->
    case Feed(Regs, Plan, Fed) of
        ok -> {ok, Got#{fed := Fed + 1}};
        {error, _} = Failed -> Failed
    end.

%% One block of Size bytes from `data` appended to Bytes: whole 32-bit words, the last
%% one's bytes beyond Size, which the controller leaves undefined, dropped (Host
%% Controller 1.7.1 (8), p.7); the mirror of erx_blk_write's padded feed.
append_block(Dev, Size, Bytes) ->
    Words = erx_device:read_fifo(Dev, data, (Size + 3) div 4, <<>>),
    <<Bytes/binary, (binary:part(Words, 0, Size))/binary>>.

%% The finished command's answer: a read's response and bytes, or the response.
answer({_Plan, #{data := {read, _Size, _Count}}, _Feed}, #{response := Response, bytes := Bytes}) ->
    {data, Response, Bytes};
answer(_Command, #{response := Response}) ->
    {response, Response}.

%% The response registers: none for CMD0, all four for an R2, resp0 otherwise.
response(_Dev, none) -> none;
response(Dev, r2) -> [erx_device:read(Dev, {resp, N}) || N <- [0, 1, 2, 3]];
response(Dev, _R48) -> erx_device:read(Dev, {resp, 0}).

poll(Fun, Ms) ->
    poll_until(Fun, now_ms() + Ms).

poll_until(Fun, Until) ->
    case Fun() of
        true -> ok;
        false ->
            case now_ms() >= Until of
                true -> timeout;
                false -> ok = timer:sleep(1), poll_until(Fun, Until)
            end
    end.

now_us() ->
    erlang:monotonic_time(microsecond).

now_ms() ->
    erlang:monotonic_time(millisecond).
