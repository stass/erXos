%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause AND BSD-3-Clause
%%
%% FreeBSD: sys/netinet/tcp_input.c
%% Copyright (c) 1982, 1986, 1988, 1990, 1993, 1994, 1995
%% The Regents of the University of California.  All rights reserved.
%% Copyright (c) 2007-2008,2010
%% Swinburne University of Technology, Melbourne, Australia.
%% Copyright (c) 2009-2010 Lawrence Stewart <lstewart@freebsd.org>
%% Copyright (c) 2010 The FreeBSD Foundation
%% Copyright (c) 2010-2011 Juniper Networks, Inc.
%% All rights reserved.
%%
%% Portions of this software were developed at the Centre for Advanced Internet
%% Architectures, Swinburne University of Technology, by Lawrence Stewart,
%% James Healy and David Hayes, made possible in part by a grant from the Cisco
%% University Research Program Fund at Community Foundation Silicon Valley.
%%
%% Portions of this software were developed at the Centre for Advanced
%% Internet Architectures, Swinburne University of Technology, Melbourne,
%% Australia by David Hayes under sponsorship from the FreeBSD Foundation.
%%
%% Portions of this software were developed by Robert N. M. Watson under
%% contract to Juniper Networks, Inc.
%%
%% Redistribution and use in source and binary forms, with or without
%% modification, are permitted provided that the following conditions
%% are met:
%% 1. Redistributions of source code must retain the above copyright
%%    notice, this list of conditions and the following disclaimer.
%% 2. Redistributions in binary form must reproduce the above copyright
%%    notice, this list of conditions and the following disclaimer in the
%%    documentation and/or other materials provided with the distribution.
%% 3. Neither the name of the University nor the names of its contributors
%%    may be used to endorse or promote products derived from this software
%%    without specific prior written permission.
%%
%% THIS SOFTWARE IS PROVIDED BY THE REGENTS AND CONTRIBUTORS ``AS IS'' AND
%% ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
%% IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
%% ARE DISCLAIMED.  IN NO EVENT SHALL THE REGENTS OR CONTRIBUTORS BE LIABLE
%% FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
%% DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
%% OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
%% HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
%% LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
%% OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
%% SUCH DAMAGE.

-module(erx_tcp_autorcvbuf).
-moduledoc """
Receive-buffer autosizing, FreeBSD's `tcp_autorcvbuf` (tcp_input.c:1425-1487) and the
period output starts for it (tcp_output.c:852-855): the one owner of the rule and of its
state, the control block's `rcv_auto` (docs/design-network-stack.md, "One owner, one
step"). The buffer grows when the peer fills it fast: a period starts when a segment is
sent, and the first in-order data segment on the fast path more than half a smoothed RTT
later ends it. If more than 3/8 of the buffer arrived in the period and the buffer is under
`tcp_autorcvbuf_max`, the buffer grows by half, to at most `tcp_autorcvbuf_max`; either way
the next period starts with the next segment sent. So a bulk receiver grows its buffer at
most twice per RTT, and a connection that only trades requests never does.

The growth is asked of the grant as `{reserve_buffer, rcv, Bytes}`, as send autosizing asks
(erx_tcp_output:sndbuf_autoscale/2), and the grant's answer is a step of its own: a size it
reserves becomes the high watermark, and output in that step advertises the larger window.
A size past `sb_max_adj`, which `sbreserve` would refuse, is not asked and turns autosizing
off; so does the grant's refusal (refused/1), as FreeBSD clears SB_AUTOSIZE on `so_rcv` when
`sbreserve` fails. The largest receive buffer is therefore the last step at or under
`sb_max_adj`, about 1.6 MiB from the initial 64 KiB, and a connection whose grant refuses
asks no more. A refused rounding of `tcp_mss` turns it off too, as it does send autosizing.

The fast path takes in-order data whose segment moves the peer's window, which FreeBSD sends
the slow way (erx_tcp_input's header_prediction), so a connection that also sends counts
those bytes where FreeBSD's does not.

FreeBSD's sysctls are fixed at their defaults: `net.inet.tcp.recvbuf_auto` on and
`net.inet.tcp.recvbuf_max` 8 MiB. Times are milliseconds, the ticks FreeBSD compares at
`hz` 1000.
""".

-include("erx_tcp.hrl").

-export([new/0, sent/2, received/3, refused/1]).
-export_type([auto/0]).

%% V_tcp_autorcvbuf_max (tcp_input.c:222), net.inet.tcp.recvbuf_max's default: the size
%% past which autosizing stops.
-define(AUTORCVBUF_MAX, (8 * 1024 * 1024)).

%% A period of autosizing: when the segment sent that started it left (rfbuf_ts, `none`
%% while no period runs) and the bytes received since the last decision (rfbuf_cnt), which
%% count before the period starts too, as FreeBSD's do.
-record(period, {since = none :: none | integer(),
                 count = 0 :: non_neg_integer()}).

-opaque auto() :: off | #period{}.

-doc "Autosizing on, with no period running (SB_AUTOSIZE set, rfbuf_ts 0).".
-spec new() -> auto().
new() -> #period{}.

-doc """
A segment was sent: it starts a period when none runs and autosizing is on
(tcp_output.c:852-855).
""".
-spec sent(#tcb{}, #tcp_ctx{}) -> #tcb{}.
sent(#tcb{rcv_auto = #period{since = none} = Period} = Tcb, #tcp_ctx{now = Now}) ->
    Tcb#tcb{rcv_auto = Period#period{since = Now div 1000}};
sent(Tcb, _) ->
    Tcb.

-doc """
`Len` bytes of in-order data arrived on the fast path (tcp_input.c:1923): the period ends
when it has run for more than half a smoothed RTT, which makes the decision; otherwise the
bytes count towards it. Returns the growth to ask of the grant, if any. A connection that
can receive no more (SBS_CANTRCVMORE) asks nothing, as FreeBSD drops the data before its
`sbreserve`.
""".
-spec received(non_neg_integer(), #tcb{}, #tcp_ctx{}) -> {#tcb{}, [erx_tcp:action()]}.
received(Len, #tcb{rcv_auto = #period{since = Since, count = Count} = Period, rtt = Rtt} = Tcb,
         #tcp_ctx{now = Now}) ->
    HalfSrtt = erx_tcp_rtt:srtt_ms(Rtt) div 2,
    case Since =/= none andalso erx_tcp_rtt:srtt(Rtt) =/= 0 andalso Now div 1000 - Since > HalfSrtt of
        true -> decide(Count, Tcb);
        false -> {Tcb#tcb{rcv_auto = Period#period{count = Count + Len}}, []}
    end;
received(_, #tcb{rcv_auto = off} = Tcb, _) ->
    {Tcb, []}.

-doc "The grant refused a growth of the receive buffer, or the owner set its size: autosizing is off for good.".
-spec refused(#tcb{}) -> #tcb{}.
refused(Tcb) ->
    Tcb#tcb{rcv_auto = off}.

%% The end of a period (tcp_input.c:1474-1482): more than 3/8 of the buffer arrived and it is
%% under the most autosizing reaches, so it grows by half; the next period starts afresh.
decide(Count, #tcb{rcv_hiwat = Hiwat, rcv_closed = Closed} = Tcb) ->
    Bytes = min(Hiwat + Hiwat div 2, ?AUTORCVBUF_MAX),
    %% A buffer of 0 or 1 byte has no half to grow by, as FreeBSD asks only a nonzero growth.
    Grows = Count > Hiwat div 2 div 4 * 3 andalso Hiwat < ?AUTORCVBUF_MAX andalso Bytes > Hiwat
        andalso not Closed,
    case {Grows, Bytes =< ?SB_MAX_ADJ} of
        {false, _} -> {Tcb#tcb{rcv_auto = #period{}}, []};
        {true, true} -> {Tcb#tcb{rcv_auto = #period{}}, [{reserve_buffer, rcv, Bytes}]};
        %% sbreserve refuses past sb_max_adj without asking the grant.
        {true, false} -> {Tcb#tcb{rcv_auto = off}, []}
    end.
