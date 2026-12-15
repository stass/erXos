%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_blk_sd).
-moduledoc """
The block driver's SD host controller transport (docs/design-storage.md,
"The SD host controller"): the device process erx_blk starts for a block
record whose peripheral is sdhci, registered as erx_blk, under erx_blk_sup
in the storage domain, over erx_device. It drives one SD memory card by
programmed I/O, at high speed where the controller and the card offer it and at
default speed otherwise, and answers the transport contract's calls (erx_blk).

It is the effect layer around three pure cores: erx_blk_sd_card, the card's
identification; erx_blk_sd_host, the `interrupt` word's decode, the divider
and one request's transfer; and erx_blk_write's SD plans, the only builders
of the commands it issues and of the blocks it writes to `data`. Every
register write but `data`'s goes through erx_blk_sd_regs, 6 us apart. The
start's controller effects, its resets, power, clock, enables and each
identification command's issue and wait, and each interrupt's delivery, go
through erx_blk_sdhci, which the SDIO host shares.

**The start** (init/1) is the design's start sequence, run whole on every
start: the record opened and its line attached; a controller left at 1.8 V
refused; DAT0 awaited; the reset for all; the version and base clock; power,
the card-detect test bits, the 400 kHz clock and the interrupt enables; then
the card's identification, each step's command issued through
erx_blk_write and its answer awaited on the line within 1 s. Each
`interrupt` word goes whole to the command in flight, whose wait
(erx_blk_sd_host:command/1) takes command complete and the data track in
either order and ignores what is not its own. Any refusal is one line in the
log and no process: init/1 returns ignore, so a missing or refused card
ends nothing and is not restarted. The one exception is an error or an exception once
the start has set the controller's high-speed enable: init/1 stops, so the storage domain's restart
runs a start that finds the enable set and stays at default speed (design, "When high
speed fails").

**Requests** run one at a time, in arrival order, each as an
erx_blk_sd_host transfer with one timer at the transfer's deadline, accepted
when its caller made the call (erx_blk), and every event, an interrupt as
much as the timer, taken through erx_blk_sd_host:step/3 so the deadlines due
at its time decide first; at most
64 wait behind it, and more are answered busy. A request the plan builders
refuse (out_of_range, bad_count) is answered before the device is touched.
A flush is the card's cache flush when the start left the cache on, under
erx_blk's `sd_cache` option (design, "The cache option"), and CMD13 alone
otherwise; one with no write issued since the last flush answered ok issues
no command. Each cache flush answered ok writes one debug line with its
time from its issue.
Any failure the transfer reports answers the request in flight and every
waiting one `{error, {device, Detail}}`, writes one line and ends the
process; erx_blk_sup restarts nothing, so the storage domain's restart runs
the start sequence again (design, "Failure").

**An interrupt** is read once from `interrupt`: a word of zero or all ones
is not this controller's and the line is answered done; otherwise its
one-to-clear bits are written back, the line is answered and the word's
events go to the start's command or to the transfer in flight, and are
dropped when no request is in flight.
""".

-behaviour(gen_server).

-export([start_link/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).
-export([card_line/2, default_speed_line/2]).

-define(IRQ_LINE, 0).
-define(MAX_WAITING, 64).
%% The start's bounds (design, "The start sequence" and "Deadlines and
%% interrupts"): each command and its data 1 s, DAT0's release 1 s (a reset's and the
%% internal clock's are erx_blk_sdhci's).
-define(STEP_MS, 1000).
-define(DAT0_MS, 1000).
-define(CLOCK_WAIT_MS, 2).
-define(IDENTIFICATION_HZ, 400000).
-define(BLOCK_WORDS, 128).
%% A write's poll of Buffer Write Enable between its blocks: at most this many reads of
%% `present`, a margin of about 500 times the 4 reads a block the board measured at either
%% clock, after which the block waits for its buffer write ready interrupt.
-define(SPACE_READS, 2000).
-define(DEPTH, 12).

%% A request: who asked, what, its plan, when it was accepted and, once offered to
%% issue, when that was (a cache flush is issued as it is offered).
-record(job, {from :: gen_server:from(), op :: read | write | flush, sector = 0 :: non_neg_integer(),
              plan :: erx_blk_write:sd_plan(), accepted :: integer(),
              offered = none :: none | integer()}).

%% dev, irq, card, base, clock and timeout, the data timeout counter, are fixed once init/1
%% returns; regs carries the last
%% spaced write's time; dirty says a write was offered since the last flush answered ok
%% (erx_blk_sd_host:dirty/2); current is the request in flight with its transfer, the
%% bytes read so far, one binary each block's FIFO run appends to, and its timer.
-record(state, {dev :: erx_device:device(), regs :: erx_blk_sd_regs:regs(), irq :: erx_irq_line:handle(),
                base :: erx_blk_sd_host:base() | undefined, clock = 0 :: non_neg_integer(),
                timeout :: 0..14 | undefined,
                max_sectors :: pos_integer() | undefined,
                card :: undefined | erx_blk_sd_card:card(),
                %% The source of the 3.3 V supply the card's check was held to, and the
                %% Maximum Current Capabilities word the start read, for its log.
                supply = {register, 0} :: {platform | register, 0..16#FFFFFFFF},
                dirty = false :: boolean(),
                current = none :: none | {#job{}, erx_blk_sd_host:transfer(), binary(), reference() | none},
                waiting = queue:new() :: queue:queue(#job{})}).

-doc "The device process of the SD block record Spec, registered as erx_blk.".
-spec start_link(erx_device_record:spec()) -> {ok, pid()} | ignore | {error, term()}.
start_link(Spec) ->
    gen_server:start_link({local, erx_blk}, ?MODULE, Spec, []).

%%% The start

%% Any exception of the sequence is one line and no process as well, as erx_blk_virtio's:
%% the application is permanent, so a raise here would end the storage domain. Only an
%% error or an exception once the high-speed enable is set (identify/2) stops it on purpose,
%% so its restart runs at default speed.
init(Spec) ->
    case try start(Spec) catch Class:Raised -> {error, {Class, Raised}} end of
        {ok, Started} ->
            log("~s", [card_line(Started#state.card, Started#state.clock)]),
            ok = default_speed_log(Started#state.card, Started#state.supply),
            {ok, Started};
        {error, {high_speed, Reason}} ->
            log("the SD card failed at high speed: ~0P; the storage domain ends", [Reason, ?DEPTH]),
            {stop, {shutdown, sd_failed}};
        {error, Reason} ->
            log("the SD card is not driven: ~0P", [Reason, ?DEPTH]),
            ignore
    end.

%% The request limit, from the record's DMA memory (erx_blk_sd_host:max_sectors/1), the same in
%% programmed I/O; a record whose memory holds no queue of one block is refused.
limit(Spec) ->
    case erx_blk_sd_host:max_sectors(dma_memory(Spec)) of
        0 -> {error, no_room_for_a_queue};
        Max -> {ok, Max}
    end.

dma_memory(#{memory := {object, _Memory, Bytes}}) -> Bytes;
dma_memory(_Spec) -> 0.

-doc """
The start's line of a started Card at Clock Hz, after the log's "erx_blk: " prefix. The
host's one reader of it is Raspi4bShell::CARD_TEXT (tools/lib/erx/raspi4b_shell.rb), which
test/host/erx_blk_sd_test.rb matches against this function's lines.
""".
-spec card_line(#{addressing := byte | block, sectors := pos_integer(), cache := atom(),
                  timing := erx_blk_sd_card:timing(), _ => _}, pos_integer()) -> io_lib:chars().
card_line(#{addressing := Addressing, sectors := Sectors, cache := Cache, timing := Timing}, Clock) ->
    io_lib:format("SD card, ~s capacity, ~b sectors, 4-bit bus at ~b Hz, ~s, cache ~s",
                  [capacity_name(Addressing), Sectors, Clock, timing_name(Timing), Cache]).

capacity_name(byte) -> "standard";
capacity_name(block) -> "high".

timing_name(high_speed) -> "high speed";
timing_name({default, {Reason, _Why}}) -> io_lib:format("default speed (~s)", [Reason]);
timing_name({default, Reason}) -> io_lib:format("default speed (~s)", [Reason]).

default_speed_log(#{timing := Timing}, Supply) ->
    case default_speed_line(Timing, Supply) of
        none -> ok;
        Line -> log("~s", [Line])
    end.

-doc """
The start's second line when the card kept default speed for its own reason
(erx_blk_sd_card's timing()): the input that decided it and the values the start read,
so a board log says which test held the card at default speed. A check names the limit
it was held to and its source, `{Source, Word}` with the Maximum Current Capabilities
word the start read (erx_blk_sd_host:supply/2): the register's word is what the
controller reports, so the line never calls it the slot's supply. `none` for any other
timing.
""".
-spec default_speed_line(erx_blk_sd_card:timing(), {platform | register, 0..16#FFFFFFFF}) ->
          io_lib:chars() | none.
default_speed_line({default, {card, {switch_function, Spec, Ccc}}}, _Supply) ->
    io_lib:format("SD card at default speed: no switch function, SCR SD_SPEC ~b and CSD command "
                  "classes ~3.16.0Bh (needs SD_SPEC 1 or more and class 10)", [Spec, Ccc]);
default_speed_line({default, {card, {check, Limit, {ok, Status}}}}, Supply) ->
    io_lib:format("SD card at default speed: CMD6 check ~s; ~s", [switch_fields(Status), limit(Limit, Supply)]);
default_speed_line({default, {card, {check, Limit, {error, malformed}}}}, Supply) ->
    io_lib:format("SD card at default speed: CMD6 check status malformed; ~s", [limit(Limit, Supply)]);
default_speed_line({default, {refused, Status}}, _Supply) ->
    io_lib:format("SD card at default speed: CMD6 set ~s", [switch_fields(Status)]);
default_speed_line(_Timing, _Supply) ->
    none.

limit(Limit, {register, Word}) ->
    io_lib:format("limit ~b mA from the Maximum Current Capabilities word ~8.16.0Bh", [Limit, Word]);
limit(Limit, {platform, Word}) ->
    io_lib:format("limit ~b mA from the platform record (Maximum Current Capabilities word ~8.16.0Bh)",
                  [Limit, Word]).

switch_fields(#{current := Current, support := Support, function := Function, version := Version,
                busy := Busy}) ->
    io_lib:format("current ~b mA, group 1 support ~4.16.0Bh, function ~b, version ~b, "
                  "group 1 busy ~4.16.0Bh", [Current, Support, Function, Version, Busy]).

start(Spec) ->
    maybe
        {ok, Max} ?= erx_step:step(dma_memory, limit(Spec)),
        {ok, Regs} ?= erx_step:step(open, erx_blk_sd_regs:open(Spec)),
        Dev = erx_blk_sd_regs:device(Regs),
        {ok, Irq} ?=erx_step:step(attach, erx_irq_line:attach(Dev, ?IRQ_LINE)),
        ok ?= erx_step:step(signalling, erx_blk_sd_host:signalling(erx_device:read(Dev, control2))),
        %% Step 1 reads the high-speed enable before the reset for all clears it.
        %% The platform record's figure for the slot's 3.3 V supply, where its row states one
        %% (docs/design-storage.md, "High speed", input 1), decides over the register.
        Platform = maps:get(supply_3v3_ma, Spec, undefined),
        MaxCurrent = erx_device:read(Dev, max_current),
        Timing = erx_blk_sd_host:timing(erx_device:read(Dev, capabilities), MaxCurrent,
                                        erx_device:read(Dev, control0), Platform),
        {Source, _Supply} = erx_blk_sd_host:supply(MaxCurrent, Platform),
        ok = dat0(Regs),
        Start = #state{dev = Dev, regs = Regs, irq = Irq, max_sectors = Max, supply = {Source, MaxCurrent}},
        {ok, Reset} ?= reset(Start, reset_all),
        ok ?= erx_step:step(version, erx_blk_sd_host:version(erx_device:read(Dev, slotisr_ver))),
        {ok, Base} ?= erx_step:step(base_clock,
                                    erx_blk_sdhci:base_clock(Reset#state.regs, maps:get(clock, Spec, undefined))),
        {ok, {Timeout, Us}} ?= erx_step:step(timeout_counter,
                                           erx_blk_sd_host:timeout_counter(erx_device:read(Dev, capabilities))),
        ok = log("SD data timeout counter ~b, ~b us at the word's timeout clock", [Timeout, Us]),
        {ok, Powered} ?= power(Reset#state{base = Base, timeout = Timeout}),
        {ok, Clocked} ?= clock(Powered, ?IDENTIFICATION_HZ),
        ok = timer:sleep(?CLOCK_WAIT_MS),
        Enabled = Clocked#state{regs = erx_blk_sdhci:enable(Clocked#state.regs)},
        identify(Enabled, erx_blk_sd_card:start(#{cache => cache_option(), timing => Timing}))
    end.

%% The cache option: erx_blk's sd_cache setting, which the storage domain's start
%% arguments give as `-erx_blk sd_cache true`; anything else leaves the cache off.
cache_option() ->
    application:get_env(erx_blk, sd_cache, false) =:= true.

%% A card still programming holds DAT0 low, and the CMD0 ahead would end its programming;
%% past 1 s the start goes on and says so.
dat0(Regs) ->
    case erx_blk_sdhci:dat0(Regs, ?DAT0_MS) of
        ok -> ok;
        timeout -> log("DAT0 still low after ~b ms; the start goes on", [?DAT0_MS])
    end.

%% The controller's effects (erx_blk_sdhci) on the state's handle.
reset(#state{regs = Regs} = S, Field) ->
    maybe
        {ok, Reset} ?= erx_blk_sdhci:reset(Regs, Field),
        {ok, S#state{regs = Reset}}
    end.

power(#state{regs = Regs} = S) ->
    maybe
        {ok, Powered} ?= erx_blk_sdhci:power(Regs),
        {ok, S#state{regs = Powered}}
    end.

clock(#state{regs = Regs, base = Base, timeout = Timeout} = S, Target) ->
    maybe
        {ok, Clocked, Hz} ?= erx_blk_sdhci:clock(Regs, Base, Timeout, Target),
        {ok, S#state{regs = Clocked, clock = Hz}}
    end.

%% Identification: each action of erx_blk_sd_card in order; an issue is always the last
%% action of a step, and its answer is the card core's next event.
identify(S, {Card, [{issue, Step}]}) ->
    {Event, Next} = command(S, Step),
    identify(Next, erx_blk_sd_card:step(Card, Event));
identify(S, {Card, [{reset, Line} | Rest]}) ->
    maybe
        {ok, Next} ?= reset(S, line_reset(Line)),
        identify(Next, {Card, Rest})
    end;
identify(S, {Card, [{wait, Ms} | Rest]}) ->
    ok = timer:sleep(Ms),
    identify(S, {Card, Rest});
identify(#state{regs = Regs} = S, {Card, [{bus_width, 4} | Rest]}) ->
    identify(S#state{regs = erx_blk_sd_regs:write_field(Regs, control0, bus_4bit, 1)}, {Card, Rest});
identify(S, {Card, [{clock, Hz} | Rest]}) ->
    maybe
        {ok, Next} ?= clock(S, Hz),
        identify(Next, {Card, Rest})
    end;
%% The high-speed enable (design, "High speed", step 2): from here every error of the start,
%% and every exception, is a failure, which ends the process rather than leaving the card
%% undriven, so the restart reads the enable set and runs at default speed.
identify(#state{regs = Regs} = S, {Card, [high_speed | Rest]}) ->
    Enabled = S#state{regs = erx_blk_sd_regs:write_field(Regs, control0, hispd, 1)},
    try identify(Enabled, {Card, Rest}) of
        {error, {high_speed, _}} = Failed -> Failed;
        {error, Reason} -> {error, {high_speed, Reason}};
        Identified -> Identified
    catch
        %% The top two frames name where it raised, so a fault of this code does not read
        %% as the card's.
        Class:Raised:Stack -> {error, {high_speed, {Class, Raised, lists:sublist(Stack, 2)}}}
    end;
identify(S, {_Card, [{identified, Card}]}) ->
    {ok, S#state{card = Card}};
identify(_S, {_Card, [{refuse, Reason}]}) ->
    {error, {refused, Reason}};
identify(_S, {_Card, [{fail, Reason}]}) ->
    {error, {high_speed, Reason}};
identify(_S, {_Card, Actions}) ->
    {error, {identify, {actions, length(Actions)}}}.

line_reset(cmd) -> reset_cmd;
line_reset(dat) -> reset_data.

%% One identification command through its plan, and its answer as the card core's event,
%% within 1 s of the issue (erx_blk_sdhci:issue/4).
command(S, Step) ->
    case erx_blk_write:sd_plan(Step) of
        {ok, Plan} -> issue(S, Plan);
        {error, Reason} -> {{error, Reason}, S}
    end.

issue(#state{regs = Regs, irq = Irq} = S, Plan) ->
    {Event, Issued} = erx_blk_sdhci:issue(Regs, Plan, {line, Irq, ?IRQ_LINE}, ?STEP_MS),
    {Event, S#state{regs = Issued}}.

%%% Requests

handle_call(info, _From, State = #state{card = Card, clock = Clock, max_sectors = Max}) ->
    #{addressing := Addressing, sectors := Sectors, cid := Cid, cache := Cache, timing := Timing} = Card,
    {reply, {ok, #{transport => sdhci, capacity => Sectors, max_sectors => Max,
                   flush => true,
                   detail => #{addressing => Addressing, clock => Clock, bus_width => 4, cid => Cid,
                               cache => Cache, timing => Timing}}}, State};
handle_call({read, current, Sector, Count, Stamp}, From, State = #state{card = Card, max_sectors = Max})
  when is_integer(Stamp) ->
    accept(From, {read, Sector, Stamp}, erx_blk_write:sd_read_plan(Sector, Count, Max, Card), State);
handle_call({write, current, Sector, Data, Stamp}, From, State = #state{card = Card, max_sectors = Max})
  when is_integer(Stamp) ->
    accept(From, {write, Sector, Stamp}, erx_blk_write:sd_write_plan(Sector, Data, Max, Card), State);
handle_call({flush, current, Stamp}, From, State = #state{card = Card}) when is_integer(Stamp) ->
    accept(From, {flush, 0, Stamp}, flush_plan(Card), State);
%% A call outside the transport contract is refused, not crashed on, as erx_blk_virtio's.
handle_call(_Other, _From, State) ->
    {reply, {error, bad_count}, State}.

handle_cast(_Other, State) ->
    {noreply, State}.

handle_info({erx_irq, Dev, ?IRQ_LINE}, State = #state{dev = Dev}) ->
    {Events, Regs} = erx_blk_sdhci:service(State#state.regs, State#state.irq),
    Serviced = State#state{regs = Regs},
    lists:foldl(fun(Event, {noreply, S}) -> transfer(S, event(S, Event));
                   (_Event, Stopped) -> Stopped
                end, {noreply, Serviced}, Events);
handle_info({timeout, Timer, tick}, State = #state{current = {_Job, _T, _Read, Timer}}) ->
    transfer(State, {tick, now_ms()});
handle_info(_Other, State) ->
    {noreply, State}.

%% An interrupt event as the transfer takes it, with the response register it carries
%% read at that event.
event(#state{dev = Dev}, command_complete) -> {command_complete, erx_device:read(Dev, {resp, 0})};
event(#state{dev = Dev}, transfer_complete) -> {transfer_complete, erx_device:read(Dev, {resp, 3})};
event(_S, Event) -> Event.

%% A request whose plan the builders made waits its turn, accepted when its caller made the
%% call (erx_blk_request:accepted/2); one they refused is answered now.
accept(_From, _Request, {error, Reason}, State) ->
    {reply, {error, Reason}, State};
accept(From, {Op, Sector, Stamp}, {ok, Plan}, State = #state{waiting = Waiting}) ->
    case queue:len(Waiting) < ?MAX_WAITING of
        true ->
            Job = #job{from = From, op = Op, sector = Sector, plan = Plan,
                       accepted = erx_blk_request:accepted(Stamp, now_ms())},
            next(State#state{waiting = queue:in(Job, Waiting)});
        false ->
            {reply, {error, busy}, State}
    end.

%% A flush's plan: with the cache on, the CMD49 that writes Flush Cache, whose block
%% write_block feeds; with it off, CMD13.
flush_plan(#{cache := on} = Card) -> erx_blk_write:sd_plan(erx_blk_sd_card:flush_step(Card));
flush_plan(Card) -> erx_blk_write:sd_status_plan(Card).

%% The next waiting request, offered to issue, when none is in flight. A write marks the
%% card dirty as it is offered, so a flush behind it in the queue is never skipped.
next(State = #state{current = none, waiting = Waiting, card = Card, dirty = Dirty}) ->
    case queue:out(Waiting) of
        {empty, _} ->
            {noreply, State};
        {{value, Job}, Rest} ->
            Now = now_ms(),
            T = erx_blk_sd_host:new(request(Job, Card, Dirty)),
            Marked = erx_blk_sd_host:dirty(Dirty, {issued, Job#job.op}),
            transfer(State#state{current = {Job#job{offered = Now}, T, <<>>, none}, waiting = Rest,
                                 dirty = Marked}, {start, Now})
    end;
next(State) ->
    {noreply, State}.

%% The transfer's request, its block count from the plan, so the blocks counted are the
%% ones the plan's command moves; a flush's, the card's cache as the start left it and
%% whether a write was offered since the last flush answered ok.
request(#job{op = flush, accepted = Accepted}, #{cache := Cache}, Dirty) ->
    #{op => flush, accepted => Accepted, cache => on_or_off(Cache), dirty => Dirty};
request(#job{op = Op, sector = Sector, plan = Plan, accepted = Accepted}, #{sectors := Sectors}, _Dirty) ->
    #{data := {_Direction, _Size, Count}} = erx_blk_write:sd_shape(Plan),
    #{op => Op, sector => Sector, count => Count, capacity => Sectors, accepted => Accepted}.

%% The card's cache as a flush sees it: on, or off however the start left it.
on_or_off(on) -> on;
on_or_off(_Off) -> off.

%% One event of the request in flight, taken at the time it is handled so the deadlines
%% due then decide first (erx_blk_sd_host:step/3), its actions performed in order, and its
%% timer moved to the transfer's next deadline. An event with no request in flight is
%% dropped.
transfer(State = #state{current = none}, _Event) ->
    {noreply, State};
transfer(State = #state{current = {Job, T, Read, Timer}}, Event) ->
    {Next, Actions} = erx_blk_sd_host:step(T, Event, now_ms()),
    perform(Actions, State#state{current = {Job, Next, Read, Timer}}).

perform([], State = #state{current = {Job, T, Read, Timer}}) ->
    {noreply, State#state{current = {Job, T, Read, rearm(Timer, erx_blk_sd_host:deadline(T))}}};
perform([Action | Rest], State = #state{current = {Job, T, Read, Timer}, regs = Regs, card = Card}) ->
    case Action of
        {issue, transfer} ->
            issued(Rest, State, erx_blk_write:sd_issue(Regs, Job#job.plan));
        {issue, status} ->
            {ok, Status} = erx_blk_write:sd_status_plan(Card),
            issued(Rest, State, erx_blk_write:sd_issue(Regs, Status));
        {issue, poll} ->
            {ok, Poll} = erx_blk_write:sd_plan(erx_blk_sd_card:poll_step(Card)),
            issued(Rest, State, erx_blk_write:sd_issue(Regs, Poll));
        read_poll ->
            Block = erx_device:read_fifo(State#state.dev, data, ?BLOCK_WORDS, <<>>),
            {Polled, More} = erx_blk_sd_host:step(T, {polled, Block}, now_ms()),
            perform(More ++ Rest, State#state{current = {Job, Polled, Read, Timer}});
        read_block ->
            %% One FIFO run of the block's words, the first byte in the low byte of the
            %% first word, appended to the binary that is the request's answer.
            Appended = erx_device:read_fifo(State#state.dev, data, ?BLOCK_WORDS, Read),
            perform(Rest, State#state{current = {Job, T, Appended, Timer}});
        await_space ->
            %% Buffer Write Enable seen: its interrupt is written back, so it raises no
            %% event, and the transfer takes the next block now; not seen within the
            %% bound: the next buffer write ready interrupt asks again.
            case space(State#state.dev, ?SPACE_READS) of
                true ->
                    Acked = erx_blk_sd_regs:write(Regs, interrupt, erx_blk_sd_host:space_ack()),
                    {Spaced, More} = erx_blk_sd_host:step(T, space, now_ms()),
                    perform(More ++ Rest, State#state{regs = Acked, current = {Job, Spaced, Read, Timer}});
                false ->
                    perform(Rest, State)
            end;
        {write_block, Index} ->
            case erx_blk_write:sd_feed(Regs, Job#job.plan, Index) of
                ok -> perform(Rest, State);
                {error, Reason} -> fail(Reason, State)
            end;
        {answer, Answer} ->
            _ = cancel(Timer),
            gen_server:reply(Job#job.from, reply(Job, Answer, Read)),
            ok = flush_logged(Job, T, Answer),
            Dirty = erx_blk_sd_host:dirty(State#state.dirty, {answered, Job#job.op, Answer}),
            next(State#state{current = none, dirty = Dirty});
        {fail, Detail} ->
            fail(Detail, State)
    end.

issued(Rest, State, {ok, Regs}) -> perform(Rest, State#state{regs = Regs});
issued(_Rest, State, {error, {device, Detail}}) -> fail(Detail, State).

%% Buffer Write Enable in `present`, read at most Reads times.
space(_Dev, 0) -> false;
space(Dev, Reads) -> erx_blk_sd_host:write_space(erx_device:read(Dev, present)) orelse space(Dev, Reads - 1).

reply(#job{op = read}, ok, Read) -> {ok, Read};
reply(_Job, ok, _Read) -> ok;
reply(_Job, {error, _} = Refused, _Read) -> Refused.

%% A cache flush answered ok, one debug line with its time from its issue, so a card's
%% flush times can be read from the log.
flush_logged(#job{offered = Offered}, T, ok) ->
    case erx_blk_sd_host:flush_kind(T) of
        cache -> log("SD cache flushed in ~b ms", [now_ms() - Offered]);
        _NoCacheFlush -> ok
    end;
flush_logged(_Job, _T, _Answer) ->
    ok.

%% The card or the controller failed: the request in flight and every waiting one are
%% answered {device, Detail}, one line names the request and the detail, and the process
%% ends (moduledoc).
fail(Detail, State = #state{current = {Job, _T, _Read, Timer}, waiting = Waiting}) ->
    _ = cancel(Timer),
    Jobs = [Job | queue:to_list(Waiting)],
    lists:foreach(fun(#job{from = From}) -> gen_server:reply(From, {error, {device, Detail}}) end, Jobs),
    Op = {Job#job.op, Job#job.sector},
    log("the SD card failed ~0P: ~0P; the storage domain ends", [Op, ?DEPTH, Detail, ?DEPTH]),
    {stop, {shutdown, sd_failed}, State#state{current = none, waiting = queue:new()}}.

rearm(Timer, Deadline) ->
    _ = cancel(Timer),
    case Deadline of
        none -> none;
        _ -> erlang:start_timer(Deadline, self(), tick, [{abs, true}])
    end.

cancel(none) -> ok;
cancel(Timer) -> erlang:cancel_timer(Timer, [{async, true}, {info, false}]).

%%% Helpers

now_ms() ->
    erlang:monotonic_time(millisecond).

%% One line of the kernel log. Its values are integers and fixed atoms of this driver's, of
%% erx_device's or of the cores', except a start's failure or exception, whose term may hold
%% bytes the card sent; erx_log escapes every byte of the line.
log(Format, Arguments) ->
    _ = erx_log:debug(["erx_blk: ", io_lib:format(Format, Arguments)]),
    ok.
