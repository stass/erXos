%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_boot).
-moduledoc """
The chip's bring-up as a pure state machine (docs/design-wifi.md, "The chip", its
"Bring-up" and "Waits"), taken through the chip's identity: function 1's block size
64 and function 2's 512, function 1 enabled and awaited ready, and the chip id and
revision read through function 1's backplane window from chipcommon's register 0.

Each answer is the next action for erx_bwfm to perform: an `sdio` step list to
run, a wait before the next read, the chip accepted, or the bring-up failed. The
process feeds back each list's answer as erx_sdio:run/3 gave it, or `waited` once
a wait has passed, with the monotonic time in ms. A wait is a timer between lists,
never a step, so the SDIO host holds no list open while the chip settles.

Everything the card answers is untrusted: an answer of another shape than the list
asked for fails the bring-up as `malformed`, and a chip other than the CYW43455
fails it as `{chip, Id, Rev}`, since the image carries only the 43455's files.
""".

-include("generated/erx_abi.hrl").

-export([start/0, next/3]).

-export_type([boot/0, action/0, reason/0]).

%% Function 1's block size 64 and function 2's 512 (if_bwfm_sdio.c:282-283).
-define(F1_BLOCK, 64).
-define(F2_BLOCK, 512).
%% The CCCR's I/O Enable and I/O Ready registers, function 1's bit in each (SDIO
%% Simplified Specification 3.00, Table 6-1, p.43).
-define(CCCR_IOE, 16#02).
-define(CCCR_IOR, 16#03).
-define(F1_BIT, 16#02).
%% Function 1's backplane window: a backplane address's bit 15 (as bit 7), bits 23:16 and
%% bits 31:24 written to 1000Ah, 1000Bh and 1000Ch; an access at the low 15 bits with bit
%% 15 set goes through the window 4 bytes wide (if_bwfm_sdio.c:768-781, 912-950;
%% if_bwfm_sdio.h:41-43, 74-76).
-define(WINDOW_LOW, 16#1000A).
-define(WINDOW_MID, 16#1000B).
-define(WINDOW_HIGH, 16#1000C).
-define(WINDOW_OFFSET_MASK, 16#7FFF).
-define(ACCESS_4B, 16#8000).
%% chipcommon's base; its register 0 holds the chip id in bits 15:0 and the revision in
%% bits 19:16 (bwfmreg.h:20-23).
-define(CHIPCOMMON, 16#18000000).
%% The CYW43455 is chip 0x4345 at every revision but 9, which is the 43456
%% (if_bwfm_sdio.c:377-381).
-define(CYW43455, 16#4345).
-define(CYW43456_REV, 9).

-doc "Where the bring-up is: the list in flight, or the ready wait and its deadline.".
-opaque boot() :: sizes | {ready, Deadline :: integer()} | identity.
-doc "What erx_bwfm does next.".
-type action() :: {run, [erx_sdio:step()]} | {wait, pos_integer()}
                | {up, #{id := ?CYW43455, rev := 0..15}} | {fail, reason()}.
-doc """
Why the bring-up failed: function 1 not ready within its bound, a chip other than the
43455, an answer of another shape than its list, a step's error with its index, or the
run's own error (`failed` when the attachment ended, `stale`, `busy`).
""".
-type reason() :: {ready, timeout} | {chip, 0..16#FFFF, 0..15} | malformed
                | {step, non_neg_integer(), term()} | atom().
-type event() :: {ok, list()} | {error, {non_neg_integer(), term()}, list()} | {error, term()} | waited.

-doc "The first action, once the card is attached: the block sizes and function 1 enabled.".
-spec start() -> {action(), boot()}.
start() ->
    {{run, [{block_size, 1, ?F1_BLOCK}, {block_size, 2, ?F2_BLOCK}, {write, 0, ?CCCR_IOE, ?F1_BIT}]}, sizes}.

-doc "The action after Event, at Now ms.".
-spec next(event(), integer(), boot()) -> {action(), boot()} | {action(), done}.
next({error, {Index, Why}, _Results}, _Now, _Boot) ->
    {{fail, {step, Index, Why}}, done};
next({error, Why}, _Now, _Boot) ->
    {{fail, Why}, done};
next({ok, [ok, ok, ok]}, Now, sizes) ->
    ready_read({ready, Now + ?ERX_WIFI_READY_BOUND_MS});
next({ok, [Ready]}, _Now, {ready, _Deadline}) when is_integer(Ready), Ready band ?F1_BIT =/= 0 ->
    {{run, window_read(?CHIPCOMMON)}, identity};
next({ok, [Ready]}, Now, {ready, Deadline} = Boot) when is_integer(Ready) ->
    case Now >= Deadline of
        true -> {{fail, {ready, timeout}}, done};
        false -> {{wait, ?ERX_WIFI_WAIT_POLL_MS}, Boot}
    end;
next(waited, _Now, {ready, _Deadline} = Boot) ->
    ready_read(Boot);
next({ok, [ok, ok, ok, <<Word:32/little>>]}, _Now, identity) ->
    {identify(Word band 16#FFFF, (Word bsr 16) band 16#F), done};
next(_Event, _Now, _Boot) ->
    {{fail, malformed}, done}.

ready_read(Boot) ->
    {{run, [{read, 0, ?CCCR_IOR}]}, Boot}.

%% The window set to Address and the 4-byte read of its register.
window_read(Address) ->
    [{write, 1, ?WINDOW_LOW, (Address bsr 8) band 16#80},
     {write, 1, ?WINDOW_MID, (Address bsr 16) band 16#FF},
     {write, 1, ?WINDOW_HIGH, (Address bsr 24) band 16#FF},
     {read, 1, (Address band ?WINDOW_OFFSET_MASK) bor ?ACCESS_4B, 4, incr}].

identify(?CYW43455, Rev) when Rev =/= ?CYW43456_REV -> {up, #{id => ?CYW43455, rev => Rev}};
identify(Id, Rev) -> {fail, {chip, Id, Rev}}.
