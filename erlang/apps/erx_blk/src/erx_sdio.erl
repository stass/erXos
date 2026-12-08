%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sdio).
-moduledoc """
The `sdio` interface (docs/design-wifi.md, "The `sdio` interface";
abi/services/sdio.txt): both sides of the WiFi domain's way to the SDIO card,
as erx_driver_ctl is for driver control.

**The client's side** is attach/1, a gen_server call to the facet the WiFi
domain holds, which answers the attachment's proxy and the caller's monitor of
it; run/3, a gen_server call to that proxy, and run/4, the same call bounded by a
deadline; and interrupt/2, which tells the
host's interrupt notice for an attachment from any other message. A client
takes a notice whose reference is not its own attachment's as nothing, and the
'DOWN' of its monitor as its attachment's end.

**The storage domain's side** is the mint, start_mint/0, a child of the storage
domain's supervisor started when the domain's declaration names the
`wifi_sdio` service, and the facet it starts for each grant to a domain other
than the system domain, which ends with the mint and with this domain's
connection to the grantee. The facet passes only an `attach`; it finds the
host by its registered name at each, answering `{error, failed}` while none is
registered, starts a proxy of the host for the attachment, erx_sdio_proxy, under
the grant's limits, and forwards it `{attach, Caller}`, Caller the grantee's
process that made the call, which becomes the host's client and hears its
notices. The proxy holds the attachment and takes its runs; a grant without
`max_request`, `in_flight` and `max_heap_size` starts no facet, so no proxy
runs unbounded.

**The request check**, check/2, is the host's decoder of a list: it admits a
list only if every step will be built by erx_blk_write's SDIO table, so a list
it admits never stops at the table, and refuses it whole otherwise, naming the
first step that fails and why. commands/2 turns one step into the table's
commands, for the check and the host's run alike.
""".

-behaviour(erx_facet).

-include("generated/erx_abi.hrl").

-export([attach/1, run/3, run/4, interrupt/2]).
-export([start_mint/0, check/2, commands/2]).
-export([mint_init/1, ran/3]).
-export([init/1, admit/3]).

-export_type([step/0, card/0, refusal/0]).

-type function_number() :: 0..?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_FUNCTION_MAX.
-type address() :: 0..?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_ADDRESS_MAX.
-type step() :: {read, function_number(), address()}
              | {write, function_number(), address(), byte()}
              | {read, function_number(), address(), pos_integer(), incr | fixed}
              | {write, function_number(), address(), binary(), incr | fixed}
              | {block_size, function_number(), pos_integer()}
              | rearm.
%% What the check knows of the attached card: the highest function it reported, the block
%% size last programmed per function, and the controller's largest block.
-type card() :: #{functions := 1..7, sizes := #{function_number() => pos_integer()},
                  largest := pos_integer()}.
-type refusal() :: steps | bytes | malformed | function | length | block_size | register.

%% How long a client waits. An attach is the bring-up, each of its commands within 1 s; a
%% run is at most the steps of the list in flight before it and its own, each at most two
%% commands of 1 s (the grant's in_flight, 2, which the attachment's proxy keeps).
-define(ATTACH_MS, 30000).
-define(RUN_MS, (2 * ?ERX_SDIO_STEPS_MAX * 2 * 1000)).
%% A function's I/O block size register, in its FBR at N00h + 10h and 11h, low byte first;
%% function 0's in the CCCR at 10h and 11h (SDIO Table 6-1, p.43; Table 6-3, p.53).
-define(BLOCK_SIZE_REG(Fn), (Fn * 16#100 + 16#10)).

%%% The client's side

-doc """
Resets the card and makes the caller its one client: the card's function count,
its I/O OCR, the attachment's reference, the attachment, its proxy in the storage
domain, which takes its runs, and the caller's monitor of it, set before the
answer returns, whose 'DOWN' is the attachment's end, the host's end and restart
included, with the proxy's reason, `detached` (`noproc` when it ended before the
monitor was set, `killed` past its heap), never a term of the host's; `no_card`, `busy`, a device
error, or `failed` while no host is registered, an absent peer the caller waits
out with erx_ladder's pause. The answer comes from the storage domain and is
checked whole, once, here: exactly the reference, the attachment on the facet's
node, the function count and the 24-bit OCR, or `{error, Why}`; anything else is
`{error, malformed}`. A facet that has ended fails the call: the caller's domain
restarts and is granted a new one.
""".
-spec attach(pid()) -> {ok, #{ref := reference(), attachment := pid(), monitor := reference(),
                              functions := 1..7, ocr := 0..16#FFFFFF}}
                       | {error, no_card | busy | failed | eperm | badarg | {device, term()} | malformed}.
attach(Facet) when is_pid(Facet) ->
    case gen_server:call(Facet, attach, ?ATTACH_MS) of
        {ok, #{ref := Ref, attachment := Attachment, functions := Functions, ocr := Ocr} = Attached}
          when map_size(Attached) =:= 4, is_reference(Ref), is_pid(Attachment), node(Attachment) =:= node(Facet),
               is_integer(Functions), Functions >= 1, Functions =< 7, is_integer(Ocr), Ocr >= 0, Ocr =< 16#FFFFFF ->
            {ok, Attached#{monitor => monitor(process, Attachment)}};
        {error, Why} = Refused ->
            case refusal(Why) of
                true -> Refused;
                false -> {error, malformed}
            end;
        _Other ->
            {error, malformed}
    end.

%% The refusals of an attach: the facet's own (erx_facet's `failed`, `busy`, `eperm`,
%% `badarg`) and the host's (`no_card`, `busy`, a device error, whose detail is the
%% host's own term, erx_sdio_host:failure/0's, shown only through the log's escaping).
refusal(Why) when Why =:= no_card; Why =:= busy; Why =:= failed; Why =:= eperm; Why =:= badarg -> true;
refusal({device, _Detail}) -> true;
refusal(_Other) -> false.

-doc """
Runs Steps on Attachment, whose reference is Ref: one result per step; or the
index of the first step that failed, why, and the results before it,
`{refused, Why}` for a list the check refused, which runs nothing; or `stale`;
`busy` past the grant's runs in flight; or `failed` when the attachment ends
before it answers.
""".
-spec run(pid(), reference(), [step()]) ->
          {ok, [byte() | binary() | ok]} | {error, {non_neg_integer(), term()}, list()} | {error, term()}.
run(Attachment, Ref, Steps) when is_pid(Attachment), is_reference(Ref), is_list(Steps) ->
    try
        gen_server:call(Attachment, {run, Ref, Steps}, ?RUN_MS)
    catch
        exit:{Ended, {gen_server, call, _}} when Ended =/= timeout -> {error, failed}
    end.

-doc """
run/3 bounded by Deadline, an absolute monotonic time in ms: the call is made from a
short-lived process of its own, killed once Deadline passes, and the answer is then
`{error, timeout}`, so neither a send the connection to the storage domain holds back
nor a command waiting on the card holds the caller past Deadline. A list cut off so may
still run at the host; the caller sends the attachment nothing itself. A process that
ends without an answer, as run/3's call past its own bound, answers `{error, failed}`.
""".
-spec run(pid(), reference(), [step()], integer()) ->
          {ok, [byte() | binary() | ok]} | {error, {non_neg_integer(), term()}, list()} | {error, term()}.
run(Attachment, Ref, Steps, Deadline)
  when is_pid(Attachment), is_reference(Ref), is_list(Steps), is_integer(Deadline) ->
    {Runner, Monitor} = spawn_monitor(?MODULE, ran, [Attachment, Ref, Steps]),
    receive
        {'DOWN', Monitor, process, Runner, {ran, Answer}} -> Answer;
        {'DOWN', Monitor, process, Runner, _Ended} -> {error, failed}
    after max(0, Deadline - erlang:monotonic_time(millisecond)) ->
        exit(Runner, kill),
        demonitor(Monitor, [flush]),
        {error, timeout}
    end.

%% run/4's process: run/3's answer as its exit reason, which only its caller's monitor
%% sees. A list may carry key material (docs/design-wifi.md, "Security"), so the process
%% is sensitive, as the chip process is.
-doc false.
-spec ran(pid(), reference(), [step()]) -> no_return().
ran(Attachment, Ref, Steps) ->
    process_flag(sensitive, true),
    exit({ran, run(Attachment, Ref, Steps)}).

-doc "Whether Message is the host's interrupt notice for the attachment Ref.".
-spec interrupt(term(), reference()) -> boolean().
interrupt({erx_origin, _Domain, {erx_sdio, Ref, interrupt}}, Ref) -> true;
interrupt(_Message, _Ref) -> false.

%%% The storage domain's side: the mint and its facets

-doc """
Starts the mint of `wifi_sdio`, linked to the caller, the storage domain's
supervisor, and names it the service's mint before it returns, so before init's
ready report.
""".
-spec start_mint() -> {ok, pid()}.
start_mint() ->
    proc_lib:start_link(?MODULE, mint_init, [self()]).

-doc false.
mint_init(Parent) ->
    ok = erx_facet:provide(wifi_sdio, self()),
    proc_lib:init_ack(Parent, {ok, self()}),
    mint(erx_kernel_records:system_domain()).

mint(System) ->
    receive
        {erx_origin, System, {erx_facet_mint, Tag, wifi_sdio, Grantee, Principal, Limits}}
          when is_integer(Tag), Tag > 0, is_integer(Grantee), Grantee > 0, is_binary(Principal), is_map(Limits) ->
            _ = erx_facet:minted(Tag, grant(System, Grantee, Limits)),
            mint(System);
        _Other ->
            mint(System)
    end.

%% The facet for Grantee, over this domain's connection to it, or the refusal: the card is
%% the WiFi domain's, never the system domain's.
grant(System, System, _Limits) ->
    {error, eperm};
grant(_System, Grantee, Limits) ->
    case erx_connections:connection(Grantee) of
        {ok, Connection} ->
            erx_facet:start(?MODULE, Limits#{grantee => Grantee, ends_with => [Connection, self()],
                                              exports => erx_dist}, #{});
        {error, _} = Error ->
            Error
    end.

-doc false.
init(#{max_request := _, in_flight := _, max_heap_size := _} = Grant) ->
    {ok, #{limits => maps:with([grantee, exports, max_request, in_flight, max_heap_size], Grant)}}.

-doc false.
admit(attach, Caller, S) ->
    case whereis(erx_sdio_host) of
        undefined ->
            {refuse, failed, S};
        Host ->
            #{limits := Limits} = S,
            {forward, erx_sdio_proxy:start(Host, Limits#{facet => self()}), {attach, Caller}, S}
    end;
admit(_Request, _Caller, S) ->
    {refuse, badarg, S}.

%%% The request check

-doc """
Checks Steps whole against Card: ok when every step will be built by
erx_blk_write's SDIO table; else the index of the first step that fails and why:
`steps` past sdio_steps_max, `bytes` past sdio_bytes_max of CMD53 data in all,
`malformed` for a term of no step's shape or outside the table's ranges,
`function` above the card's functions, `length` for a CMD53 no mode carries,
`block_size` outside 1 to the smaller of 2,048 and the controller's largest
block, and `register` for a write of function 0 other than a CMD52 of a CCCR
register the client owns (docs/design-wifi.md, "The `sdio` interface"). A `block_size` step
sets its function's size for the steps after it. Total over any term.
""".
-spec check(term(), card()) -> ok | {error, {non_neg_integer(), refusal()}}.
check(Steps, #{sizes := Sizes} = Card) ->
    walk(Steps, 0, 0, Sizes, Card).

walk([], _Index, _Bytes, _Sizes, _Card) ->
    ok;
walk([_ | _], ?ERX_SDIO_STEPS_MAX, _Bytes, _Sizes, _Card) ->
    {error, {?ERX_SDIO_STEPS_MAX, steps}};
walk([Step | Rest], Index, Bytes, Sizes, Card) ->
    case step(Step, Sizes, Card) of
        {ok, Data, Sized} when Bytes + Data =< ?ERX_SDIO_BYTES_MAX ->
            walk(Rest, Index + 1, Bytes + Data, Sized, Card);
        {ok, _Data, _Sized} ->
            {error, {Index, bytes}};
        {error, Why} ->
            {error, {Index, Why}}
    end;
walk(_Tail, Index, _Bytes, _Sizes, _Card) ->
    {error, {Index, malformed}}.

%% One step: its CMD53 data bytes and the sizes after it, or why it is refused.
step(rearm, Sizes, _Card) ->
    {ok, 0, Sizes};
step(Step, Sizes, #{functions := Functions, largest := Largest}) ->
    maybe
        {ok, Commands} ?= commands(Step, Sizes),
        ok ?= sized(Step, Largest),
        ok ?= planned(Commands),
        ok ?= within(element(2, Step), Functions),
        ok ?= reaches(Step),
        {ok, data(Step), resized(Step, Sizes)}
    end.

%% Every command one the table builds; its refusal is the step's shape or its length.
planned([]) ->
    ok;
planned([Command | Rest]) ->
    case erx_blk_write:sdio_plan(Command) of
        {ok, _Plan} -> planned(Rest);
        {error, {sdio_refused, {length, _Direction}}} -> {error, length};
        {error, {sdio_refused, _Why}} -> {error, malformed}
    end.

within(Fn, Functions) when Fn =< Functions -> ok;
within(_Fn, _Functions) -> {error, function}.

sized({block_size, _Fn, Size}, Largest) ->
    case erx_blk_write:sdio_block_size(Size, Largest) of
        true -> ok;
        false -> {error, block_size}
    end;
sized(_Step, _Largest) ->
    ok.

%% A client writes function 0 by CMD52 alone, and only the CCCR registers it owns: the
%% function enables 02h, the interrupt enables 04h and the vendor area F0h to FFh (SDIO
%% Table 6-1, p.43; Table 6-2, pp.44-52). Every other function-0 address is the host's or
%% read-only: the rest of the CCCR, every FBR byte (Tables 6-3 and 6-4, pp.53-55), whose
%% block size only a block_size step writes, and the CIS. No client needs a CMD53 write of
%% function 0, so none is admitted.
reaches({write, 0, Addr, Byte}) when is_integer(Byte) ->
    client_owned(Addr);
reaches({write, 0, _Addr, _Bytes, _Incr}) ->
    {error, register};
reaches(_Step) ->
    ok.

client_owned(16#02) -> ok;
%% erx-seed: sdio-cccr-12h
client_owned(16#04) -> ok;
client_owned(Addr) when Addr >= 16#F0, Addr =< 16#FF -> ok;
client_owned(_Addr) -> {error, register}.

data({read, _Fn, _Addr, Len, _Incr}) -> Len;
data({write, _Fn, _Addr, Bytes, _Incr}) -> byte_size(Bytes);
data(_Step) -> 0.

resized({block_size, Fn, Size}, Sizes) -> Sizes#{Fn => Size};
resized(_Step, Sizes) -> Sizes.

-doc """
The commands of erx_blk_write's SDIO table that one step issues, by the block
sizes programmed so far: a CMD52 for a register step, a CMD53 in the mode
erx_blk_write:sdio_mode/2 decides, and the two CMD52 writes of a function's
block size register for `block_size`. `length` when no mode carries a CMD53,
`malformed` for a term of no step's shape; the table checks each command's
ranges when it builds it.
""".
-spec commands(term(), #{function_number() => pos_integer()}) ->
          {ok, [erx_blk_write:sdio_step()]} | {error, length | malformed}.
commands({read, Fn, Addr}, _Sizes) ->
    {ok, [{direct, read, Fn, Addr}]};
commands({write, Fn, Addr, Byte}, _Sizes) ->
    {ok, [{direct, write, Fn, Addr, Byte}]};
commands({read, Fn, Addr, Len, Incr}, Sizes) ->
    case erx_blk_write:sdio_mode(Len, maps:get(Fn, Sizes, none)) of
        bytes -> {ok, [{extended, read, Fn, Addr, Incr, {bytes, Len}}]};
        {blocks, _Size, _Count} = Blocks -> {ok, [{extended, read, Fn, Addr, Incr, Blocks}]};
        refused -> {error, length}
    end;
commands({write, Fn, Addr, Bytes, Incr}, Sizes) when is_binary(Bytes) ->
    case erx_blk_write:sdio_mode(byte_size(Bytes), maps:get(Fn, Sizes, none)) of
        bytes -> {ok, [{extended, write, Fn, Addr, Incr, {bytes, Bytes}}]};
        {blocks, Size, _Count} -> {ok, [{extended, write, Fn, Addr, Incr, {blocks, Size, Bytes}}]};
        refused -> {error, length}
    end;
commands({block_size, Fn, Size}, _Sizes)
  when is_integer(Fn), Fn >= 0, Fn =< ?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_FUNCTION_MAX, is_integer(Size) ->
    {ok, [{direct, write, 0, ?BLOCK_SIZE_REG(Fn), Size band 16#FF},
          {direct, write, 0, ?BLOCK_SIZE_REG(Fn) + 1, Size bsr 8}]};
commands(_Step, _Sizes) ->
    {error, malformed}.
