%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_ifconfig).
-moduledoc """
`ifconfig [-a] [interface]`: writes the network interfaces' state as FreeBSD's ifconfig
does (sbin/ifconfig), every interface without an operand or under `-a`, and the one
named otherwise. Of the parameters FreeBSD's takes it takes four, all of `wlan0`'s
(docs/design-wifi.md, "Control and inspection", "`ifconfig`"): `scan`, `list scan`,
`country CC` and `ssid NAME`, the last with FreeBSD's `authmode open` after it (or `ssid
-`). Any other further operand, an address or a parameter to set, is a usage
error, since interfaces are configured by the network domain's configuration and DHCP,
not from the shell.

The state comes from the domain's grant, its `interfaces` operation through
erx_inet:call/1, which checks the answer (erx_sock_admit); the command calls no module of
the stack and reads none of its tables. Each interface is written in FreeBSD's
layout and order, one tab before each line after the first:

    vtnet0: flags=1008843<UP,BROADCAST,RUNNING,SIMPLEX,MULTICAST,LOWER_UP> metric 0 mtu 1500
    	ether 52:54:00:12:34:56
    	inet 10.0.2.15 netmask 0xffffff00 broadcast 10.0.2.255
    	status: active

The loopback interface, the one without a link-layer address, has the flags
`if_loop.c` sets (LOOPBACK, MULTICAST), up and running, with LOWER_UP, which FreeBSD 15's
netlink sets for an interface of no Ethernet type that is up (`iface.c:183-190`, `:312`), and
neither an `ether` nor a `status` line:

    lo0: flags=1008049<UP,LOOPBACK,RUNNING,MULTICAST,LOWER_UP> metric 0 mtu 16384
    	inet 127.0.0.1 netmask 0xff000000

The flags of an Ethernet interface are those of the Ethernet interfaces the stack drives
(`if_ethersubr.c` sets BROADCAST, SIMPLEX and MULTICAST; the interface is administratively
up and its driver running), with LOWER_UP while the link is up, as FreeBSD 15 shows it; the status is
`active` or `no carrier`. A line FreeBSD writes from state the stack does not keep
(`options`, `media`, `nd6`, a metric other than 0) is left out, never made up. An
interface name is written through the field escape (erx_text:escape_field/1), although
the stack's names are its own.

A name no interface has is reported as FreeBSD reports it, `ifconfig: interface NAME does
not exist`, with status 1; a grant that does not answer is reported as `ifconfig: network
stack: ...`, with status 1.

`wlan0` also shows the 802.11 lines of FreeBSD's ieee80211_status
(sbin/ifconfig/ifieee80211.c:5164) for the fields `/proc`'s `wifi` shows the session,
read through erx_inspector as ntpctl reads its records:

    	ssid home channel 6 bssid 02:11:22:33:44:07
    	country US

The `ssid` line names the SSID of the BSS the station joins or has joined, and while it
joins none the SSID `want` names, or none for `any` and `none`, as FreeBSD names the
desired SSID until it associates (net80211/ieee80211_ioctl.c:793-804); the SSID is
written as print_string writes it in the C locale (`:6006-6035`): as it is when every
byte is printable ASCII, in double quotes when it holds a space or is empty, and
otherwise whole as `0x` and hexadecimal. Unlike FreeBSD's, which takes a NUL for
printable and cuts the name there, a NUL is written in hexadecimal too, so every byte
from the air reaches the terminal as printable ASCII; that form, which `list scan`
shares, is an SSID's one escape. `channel` follows while a BSS is joined,
without the frequency and the channel's flags FreeBSD writes in parentheses, since
`/proc` gives the channel's number alone; `bssid` follows while one is joined. A
`/proc` answer that gives neither the joined SSID nor `want` writes no `ssid` line. The
country is written as print_regdomain writes it without `-v` (`:4846-4852`), while one
is set. The lines stand before the `status` line, as FreeBSD writes a wireless
interface's; that order follows its address families' registration
(ifconfig.c:925-929, `:954-966`), which the link sets and no source erXos reads
states, so it is unverified.

The WiFi parameters reach the WiFi domain's tree, `/svc/wifi`, and `/proc`, not the
stack, so they work while the stack lists no `wlan0`:

* `wlan0 scan` writes `scan` to the tree's `ctl` through erx_svc_client:command/3 and
  lists the results when the write answers, at the scan's end (scan_and_wait,
  `:4068-4117`). The write waits `wifi_scan_answer_ms`, the station's bound for
  answering a scan; a station that has not answered by then is an outcome
  unknown, reported with status 1 as `country` reports one. A tree `/svc` does not hold
  or one the session may not write, and a scan refused `ebusy`, list the last results
  without scanning, as FreeBSD lists its cache whatever its scan request answers
  (`:4093-4097`); any other refusal, `enxio` while the radio is down among them, is
  reported with status 1.
* `wlan0 list scan` lists without scanning: `/proc`'s `wifi scan`, one entries call,
  in its order, in list_scan's columns (`:4011-4066`). A header comes before the first
  BSS and none without one (`:4019-4020`). The SSID is written as copy_essid writes it
  (`:3671-3702`): as it is when every byte is printable ASCII, `0x20` to `0x7e`, and
  otherwise whole as `0x` and hexadecimal; a text longer than the column's 32 is cut to
  29 and `...`. Unlike FreeBSD's, whose printf precision is the SSID's length and so
  cuts the hexadecimal form of a short SSID, nothing else cuts it. So every byte from
  the air reaches the terminal as printable ASCII. BSSID is the address as `/proc`
  gives it, through the field escape; CHAN the channel; RATE the highest rate, its
  basic-rate bit masked off, halved, in Mbit/s (getmaxrate, `:2604-2614`); S:N the
  signal and the noise in dBm; INT the beacon interval; CAPS getcaps' letters
  (`:2617-2646`), cut to four. Then each element printies names without `-v`
  (`:3875-3964`) by its tag: the ids of `ieee80211_eid` other than the vendor
  element's, three extension ids of `ieee80211_eid_ext` (printexties, `:3850-3871`)
  and the vendor elements of `ieee80211_vendor_ie` (`:3752-3787`), walked by
  erx_wifi_elements, so the WiFi domain and ifconfig agree where an element ends; a
  list that does not walk names none. A listing `/proc` answers partial, or a BSS
  record without every column's value, writes the rows it has and reports `partial`
  with status 1; an error is reported with status 1.
* `wlan0 country CC` writes `country CC` through erx_svc_client:command/3, within
  `svc_wait_max`, as the station answers it once the chip confirms the country, and
  reports a refusal, `einval` for anything but two letters `A` to `Z` and `ebusy` while
  the radio is up among them, or an answer lost, with status 1. A session without the
  tree is told `wifi not running?`, as btpair tells one without its tree.
* `wlan0 ssid NAME` writes `ssid NAME`, `wlan0 ssid NAME authmode open` writes `ssid
  NAME open` (`authmode`, `:859-878`), and `wlan0 ssid -` writes `ssid -`, FreeBSD's
  way to clear the SSID (ifconfig.8); each is answered at once and reported as
  `country` is; `ssid ''` is `ssid -`, as FreeBSD takes the empty SSID for any. A NAME
  FreeBSD reads otherwise than the `ctl` line would, one beginning `0x` (hexadecimal
  bytes, get_string, `:5950-5962`) or a digit and `:` (an SSID's index, set80211ssid,
  `:614-618`), one past 32 bytes, and one with a space or a tab, which the line cannot
  carry as one word, is refused before writing and reported with status 1.

The selection and the layout are a pure core, select/2, flags/1, interface/2,
ieee80211_status/1 and list_scan/1, which the tests drive directly; scan/2 takes the write it
makes as a function, and answered/3 what a `country` or `ssid` write answered; run/2 asks the
stack, `/proc` and the tree and writes the lines.
""".

-behaviour(erx_cmd).
-erx_command(ifconfig).
-erx_usage("ifconfig [-a] [interface] | ifconfig wlan0 scan | list scan | country CC | ssid NAME [authmode open] | ssid -").
%% The network stack is a service of the system domain: a session reaches it
%% only through its net facet, which the shell checks for every operand, the WiFi
%% parameters' too. The WiFi parameters write the wifi tree through erx_svc_client,
%% so they declare it with -erx_needs_some, which the shell does not check: a session
%% without the tree or the inspector is told so.
-erx_needs([net]).
-erx_needs_some([wifi]).

-include("generated/erx_abi.hrl").

-export([run/2]).
-export([select/2, flags/1, interface/1, interface/2, ieee80211_status/1, list_scan/1, scan/2, answered/3]).

-export_type([interface/0]).

-doc "An interface as the grant's `interfaces` operation answers it, checked.".
-type interface() :: #{name := binary(), lladdr := <<_:48>> | none, mtu := pos_integer(), link := up | down,
                       config := static | dhcp,
                       addrs := [#{addr := inet:ip_address(), plen := 0..128, broadcast => inet:ip4_address()}]}.

%% FreeBSD's flag bits (net/if.h) and names (sbin/ifconfig/ifconfig.c IFFBITS), in bit order.
-define(FLAG_BITS, [{up, 16#1, <<"UP">>}, {broadcast, 16#2, <<"BROADCAST">>},
                    {loopback, 16#8, <<"LOOPBACK">>},
                    {running, 16#40, <<"RUNNING">>}, {simplex, 16#800, <<"SIMPLEX">>},
                    {multicast, 16#8000, <<"MULTICAST">>}, {lower_up, 16#1000000, <<"LOWER_UP">>}]).
%% The WiFi interface, the one the WiFi domain lends and its tree serves.
-define(WLAN, <<"wlan0">>).
%% getcaps' letters, in its order (ifieee80211.c:2617-2646).
-define(CAPS, [{?ERX_IEEE80211_CAPINFO_ESS, $E}, {?ERX_IEEE80211_CAPINFO_IBSS, $I},
               {?ERX_IEEE80211_CAPINFO_CF_POLLABLE, $c}, {?ERX_IEEE80211_CAPINFO_CF_POLLREQ, $C},
               {?ERX_IEEE80211_CAPINFO_PRIVACY, $P}, {?ERX_IEEE80211_CAPINFO_SHORT_PREAMBLE, $S},
               {?ERX_IEEE80211_CAPINFO_PBCC, $B}, {?ERX_IEEE80211_CAPINFO_CHNL_AGILITY, $A},
               {?ERX_IEEE80211_CAPINFO_SHORT_SLOTTIME, $s}, {?ERX_IEEE80211_CAPINFO_RSN, $R},
               {?ERX_IEEE80211_CAPINFO_DSSSOFDM, $D}]).
%% The extension ids printexties names (ifieee80211.c:3850-3871).
-define(EXT_TAGS, [?ERX_IEEE80211_EID_EXT_HECAP, ?ERX_IEEE80211_EID_EXT_HEOPER,
                   ?ERX_IEEE80211_EID_EXT_MU_EDCA_PARAM_SET]).
%% How long `scan` waits for the station's answer: its bound for a scan.
-define(SCAN_WAIT, ?ERX_WIFI_SCAN_ANSWER_MS).
%% The SSID column's width, IEEE80211_NWID_LEN.
-define(SSID_COLUMN, ?ERX_IEEE80211_SSID_MAX).
-define(FAILED, {error, {reported, <<"1">>}}).

%%% The command

run(Args, Ctx) ->
    case erx_cmd:getopt(Args, "a") of
        {ok, _Flags, [?WLAN | [_ | _] = Parameters]} ->
            wlan(Parameters, Ctx);
        {ok, _Flags, Operands} when length(Operands) =< 1 ->
            show(Operands, Ctx);
        {ok, _Flags, _Operands} ->
            {error, usage};
        {error, usage} ->
            {error, usage}
    end.

show(Operands, Ctx) ->
    case erx_inet:call(interfaces) of
        {ok, Interfaces} ->
            case select(Operands, Interfaces) of
                {ok, Selected} ->
                    erx_cmd:write(Ctx, [interface(I, wireless(I)) || I <- Selected]);
                {error, {no_interface, Name}} ->
                    erx_cmd:diagnostic(Ctx, [<<"ifconfig: interface ">>, Name, <<" does not exist">>]),
                    ?FAILED
            end;
        {error, Reason} ->
            erx_cmd:report(Ctx, <<"network stack">>, Reason),
            ?FAILED
    end.

%% wlan0's 802.11 lines, from `/proc`'s `wifi`; none for any other interface.
wireless(#{name := ?WLAN}) -> ieee80211_status(erx_inspector:inspect([wifi]));
wireless(#{}) -> [].

wlan([<<"scan">>], Ctx) ->
    scan(fun(Line, Wait) -> erx_svc_client:command(<<"wifi">>, Line, Wait) end, Ctx);
wlan([<<"list">>, <<"scan">>], Ctx) ->
    listed(Ctx);
wlan([<<"country">>, Country], Ctx) ->
    command(<<"country">>, [<<"country ">>, Country], Ctx);
wlan([<<"ssid">>, Clear], Ctx) when Clear =:= <<"-">>; Clear =:= <<>> ->
    command(<<"ssid">>, <<"ssid -">>, Ctx);
wlan([<<"ssid">>, Name], Ctx) ->
    ssid(Name, [], Ctx);
wlan([<<"ssid">>, Name, <<"authmode">>, <<"open">>], Ctx) ->
    ssid(Name, <<" open">>, Ctx);
wlan(_Parameters, _Ctx) ->
    {error, usage}.

%% `ssid NAME`, Mode after it, written unless refused_ssid/1 refuses NAME.
ssid(Name, Mode, Ctx) ->
    case refused_ssid(Name) of
        none -> command(<<"ssid">>, [<<"ssid ">>, Name, Mode], Ctx);
        Why -> failed(Ctx, <<"wlan0: ssid">>, Why)
    end.

%% Why NAME is not written, or none: FreeBSD reads a NAME beginning `0x` as hexadecimal
%% bytes (get_string, ifieee80211.c:5950-5962) and one beginning with a digit and `:` as
%% an SSID's index (set80211ssid, `:614-618`), neither of which the ctl line takes; a
%% NAME past IEEE80211_NWID_LEN is refused as get_string refuses it; and the line cannot
%% carry a space or a tab inside one word.
refused_ssid(<<"0", X, _/binary>>) when X =:= $x; X =:= $X ->
    <<"hexadecimal SSIDs are not supported">>;
refused_ssid(<<Digit, $:, _, _/binary>>) when Digit >= $0, Digit =< $9 ->
    <<"SSID indexes are not supported">>;
refused_ssid(Name) when byte_size(Name) > ?ERX_IEEE80211_SSID_MAX ->
    <<"string too long">>;
refused_ssid(Name) ->
    case binary:match(Name, [<<" ">>, <<"\t">>]) of
        nomatch -> none;
        _Found -> <<"an SSID with a space or a tab is not supported">>
    end.

%% Line written to the tree's ctl, answered within svc_wait_max, and its answer reported
%% under Parameter.
command(Parameter, Line, Ctx) ->
    Answer = erx_svc_client:command(<<"wifi">>, iolist_to_binary([Line, $\n]), ?ERX_SVC_WAIT_MAX),
    answered(Parameter, Answer, Ctx).

-doc """
`ifconfig wlan0 scan` through Command, which writes a line to the tree's `ctl` once and
waits at most the milliseconds it is given, as erx_svc_client:command/3 does: lists the
results once the write answers, at the scan's end, or at once when it answers `ebusy`;
lists the last results without scanning for a tree `/svc` does not hold or a read-only
grant's `erofs`; reports an outcome unknown and any other refusal with status 1.
""".
-spec scan(fun((binary(), pos_integer()) -> ok | {error, file:posix()} | not_serving | unknown),
           erx_cmd:ctx()) -> ok | {error, {reported, binary()}}.
scan(Command, Ctx) ->
    case Command(<<"scan\n">>, ?SCAN_WAIT) of
        ok -> listed(Ctx);
        {error, ebusy} -> listed(Ctx);
        {error, erofs} -> listed(Ctx);
        not_serving -> listed(Ctx);
        unknown -> failed(Ctx, <<"wlan0: scan">>, <<"outcome unknown">>);
        {error, Reason} -> failed(Ctx, <<"wlan0: scan">>, Reason)
    end.

-doc """
`ifconfig wlan0 country CC` or `ifconfig wlan0 ssid ...` from Answer, what writing the
Parameter's command answered: nothing for `ok`; a refusal, a tree `/svc` does not hold,
or an answer lost, reported with status 1.
""".
-spec answered(binary(), ok | {error, file:posix()} | not_serving | unknown, erx_cmd:ctx()) ->
          ok | {error, {reported, binary()}}.
answered(_Parameter, ok, _Ctx) ->
    ok;
answered(Parameter, not_serving, Ctx) ->
    failed(Ctx, [<<"wlan0: ">>, Parameter], <<"wifi not running?">>);
answered(Parameter, unknown, Ctx) ->
    failed(Ctx, [<<"wlan0: ">>, Parameter], <<"outcome unknown">>);
answered(Parameter, {error, Reason}, Ctx) ->
    failed(Ctx, [<<"wlan0: ">>, Parameter], Reason).

%% The last scan's BSSs from `/proc`, written.
listed(Ctx) ->
    case list_scan(erx_inspector:entries([wifi, scan])) of
        {ok, Lines} ->
            erx_cmd:write(Ctx, Lines);
        {partial, Lines} ->
            ok = erx_cmd:write(Ctx, Lines),
            failed(Ctx, <<"wlan0: list scan">>, partial);
        {error, Reason} ->
            failed(Ctx, <<"wlan0: list scan">>, Reason)
    end.

failed(Ctx, Subject, Reason) ->
    erx_cmd:report(Ctx, Subject, Reason),
    ?FAILED.

%%% The core

-doc """
The interfaces an operand list selects: every one for none, the one named for a name, or
`no_interface` with the name when none has it.
""".
-spec select([binary()], [interface()]) ->
          {ok, [interface()]} | {error, {no_interface, binary()}}.
select([], Interfaces) ->
    {ok, Interfaces};
select([Name], Interfaces) ->
    case [I || #{name := N} = I <- Interfaces, N =:= Name] of
        [] -> {error, {no_interface, Name}};
        Found -> {ok, Found}
    end.

-doc "The flags of an interface, by name in FreeBSD's bit order.".
-spec flags(interface()) -> [atom()].
flags(#{lladdr := none, link := Link}) ->
    [up, loopback, running, multicast] ++ [lower_up || Link =:= up];
flags(#{link := Link}) ->
    [up, broadcast, running, simplex, multicast] ++ [lower_up || Link =:= up].

-doc "The lines ifconfig writes for one interface with no 802.11 lines.".
-spec interface(interface()) -> iodata().
interface(I) ->
    interface(I, []).

-doc "The lines ifconfig writes for one interface, its 802.11 lines Wireless among them.".
-spec interface(interface(), iodata()) -> iodata().
interface(#{name := Name, lladdr := Lladdr, mtu := Mtu, link := Link, addrs := Addrs} = I, Wireless) ->
    Flags = flags(I),
    Bits = lists:sum([Bit || {Flag, Bit, _} <- ?FLAG_BITS, lists:member(Flag, Flags)]),
    Names = [Text || {Flag, _, Text} <- ?FLAG_BITS, lists:member(Flag, Flags)],
    [erx_text:escape_field(Name), <<": flags=">>, hex(Bits, 1), $<,
     lists:join($,, Names), <<"> metric 0 mtu ">>, integer_to_binary(Mtu), $\n,
     link_lines(Lladdr, [inet(A) || #{addr := {_, _, _, _}} = A <- Addrs], Wireless, Link)].

%% An Ethernet interface's address lines and its 802.11 lines between its link-layer
%% address and its media status; the loopback interface has neither, as FreeBSD 15 writes
%% lo0: no AF_LINK address (if_getaddrlen 0, sys/netlink/route/iface.c:320) and no media
%% (looioctl answers SIOCGIFMEDIA with EINVAL, if_loop.c:442, so media_status writes
%% nothing).
link_lines(none, Inet, _Wireless, _Link) ->
    Inet;
link_lines(Lladdr, Inet, Wireless, Link) ->
    [<<"\tether ">>, ether(Lladdr), $\n, Inet, Wireless, <<"\tstatus: ">>, status(Link), $\n].

%% ether_ntoa's layout: lower-case hex, two digits each, separated by colons.
ether(Lladdr) ->
    lists:join($:, [hex(Byte, 2) || <<Byte>> <= Lladdr]).

%% in_status: the address, the netmask in hex as `0x%lx` writes it, the broadcast address
%% when there is one.
inet(#{addr := Addr, plen := Plen} = A) ->
    Mask = (16#ffffffff bsl (32 - Plen)) band 16#ffffffff,
    [<<"\tinet ">>, inet:ntoa(Addr), <<" netmask 0x">>, hex(Mask, 1),
     case A of
         #{broadcast := Broadcast} -> [<<" broadcast ">>, inet:ntoa(Broadcast)];
         #{} -> []
     end, $\n].

status(up) -> <<"active">>;
status(down) -> <<"no carrier">>.

%% N in lower-case hex, padded with zeros to at least Width digits, as printf's `%0*x`.
hex(N, Width) ->
    Digits = string:lowercase(integer_to_list(N, 16)),
    lists:duplicate(max(0, Width - length(Digits)), $0) ++ Digits.

%%% The 802.11 lines

-doc """
wlan0's 802.11 lines from Answer, `/proc`'s `wifi` as the session sees it: the `ssid`
line, with the channel and the BSSID while a BSS is joined, and the country while one
is set; nothing for a field the answer does not give.
""".
-spec ieee80211_status(erx_inspector:answer()) -> iodata().
ieee80211_status({ok, #{attrs := Attrs}}) ->
    [ssid_line(Attrs), country_line(Attrs)];
ieee80211_status(_Answer) ->
    [].

%% `ssid NAME[ channel N][ bssid B]` (ifieee80211.c:5190-5222), or nothing when the
%% answer gives neither the joined SSID nor `want`.
ssid_line(Attrs) ->
    case named_ssid(value(ssid, Attrs), value(want, Attrs)) of
        no_line ->
            [];
        {ok, Ssid} ->
            [<<"\tssid ">>, print_string(Ssid), optional(<<" channel ">>, value(channel, Attrs)),
             optional(<<" bssid ">>, value(bssid, Attrs)), $\n]
    end.

%% Label and the value when Value is one: a channel's number, or an address through the
%% field escape; nothing for a value the answer does not give.
optional(Label, {ok, Channel}) when is_integer(Channel) -> [Label, integer_to_binary(Channel)];
optional(Label, {ok, Address}) when is_binary(Address) -> [Label, erx_text:escape_field(Address)];
optional(_Label, _Missing) -> [].

%% The SSID FreeBSD names: the joined BSS's; while none is joined, which leaves the SSID
%% out of the record, the one `want` names, `only NAME` or `open NAME`, and the empty
%% SSID for `want` `any` or `none`.
named_ssid({ok, Ssid}, _Want) when is_binary(Ssid) -> {ok, Ssid};
named_ssid(missing, {ok, <<"only ", Ssid/binary>>}) -> {ok, Ssid};
named_ssid(missing, {ok, <<"open ", Ssid/binary>>}) -> {ok, Ssid};
named_ssid(missing, {ok, Want}) when Want =:= <<"any">>; Want =:= <<"none">> -> {ok, <<>>};
named_ssid(_Ssid, _Want) -> no_line.

country_line(Attrs) ->
    case value(country, Attrs) of
        {ok, Country} when is_binary(Country) -> [<<"\tcountry ">>, erx_text:escape_field(Country), $\n];
        _Missing -> []
    end.

%% Key's value in a record's attributes, or `missing` when the record has none to give.
%% ifconfig reads only attributes the schema marks `visible any`, so no session's scope
%% hides one: a missing attribute is one with no value (docs/design-live.md,
%% "Inspection records"), never a failed read, which keeps its status.
value(Key, Attrs) ->
    case Attrs of
        #{Key := {_Reporter, Value}} -> Value;
        #{} -> missing
    end.

%% print_string in the C locale (ifieee80211.c:6006-6035): ssid_text/1's text, in double
%% quotes when the SSID is printable and holds a space or is empty.
print_string(Ssid) ->
    case ssid_text(Ssid) of
        <<>> -> <<"\"\"">>;
        Ssid -> case binary:match(Ssid, <<" ">>) of
                    nomatch -> Ssid;
                    _Space -> <<$", Ssid/binary, $">>
                end;
        Hex -> Hex
    end.

%% An SSID from the air as the terminal is given it, the one escape of an SSID on both
%% the `ssid` line and `list scan`: the SSID itself when every byte is printable ASCII,
%% `0x20` to `0x7e`, else `0x` and its bytes in hexadecimal, whole, as copy_essid and
%% print_string in the C locale write it (`:3671-3702`, `:6006-6035`). A NUL, which
%% print_string takes for the name's end, is not printable here. Its text is printable
%% ASCII alone, which the console line's escape would pass unchanged.
ssid_text(Ssid) ->
    case lists:all(fun(Byte) -> Byte >= 16#20 andalso Byte =< 16#7e end, binary_to_list(Ssid)) of
        true -> Ssid;
        false -> <<"0x", (binary:encode_hex(Ssid, lowercase))/binary>>
    end.

-doc """
The lines `ifconfig wlan0 list scan` writes for Entries, `/proc`'s `wifi scan` as the
session sees it: a header and a row for each BSS record that gives every column, and
`partial` when the listing is partial or a record does not.
""".
-spec list_scan(erx_inspector:entries()) -> {ok | partial, iodata()} | {error, term()}.
list_scan({Status, Records}) when Status =:= ok; Status =:= partial ->
    Rows = [Row || Record <- Records, {ok, Row} <- [row(Record)]],
    Whole = Status =:= ok andalso length(Rows) =:= length(Records),
    {case Whole of true -> ok; false -> partial end, [header(Rows), Rows]};
list_scan({error, Reason}) ->
    {error, Reason}.

%% list_scan's header, "%-32.32s  %-17.17s  %4s %4s   %-7s  %3s %4s\n", before the first
%% row and only then (ifieee80211.c:4019-4032).
header([]) ->
    [];
header(_Rows) ->
    [left(<<"SSID/MESH ID">>, ?SSID_COLUMN), <<"  ">>, left(<<"BSSID">>, 17), <<"  ">>,
     right(<<"CHAN">>, 4), $\s, right(<<"RATE">>, 4), <<"   ">>, left(<<" S:N">>, 7), <<"  ">>,
     right(<<"INT">>, 3), $\s, right(<<"CAPS">>, 4), $\n].

%% A BSS's row, "%-32.*s  %s  %3d  %3dM %4d:%-4d %4d %-4.4s", then its elements' tags
%% (ifieee80211.c:4045-4060); a record without every column's value gives none.
row(#{attrs := #{bssid := {_, {ok, Bssid}}, ssid := {_, {ok, Ssid}}, channel := {_, {ok, Channel}},
                 signal := {_, {ok, Signal}}, noise := {_, {ok, Noise}}, beacon := {_, {ok, Beacon}},
                 capability := {_, {ok, Capability}}, rates := {_, {ok, Rates}},
                 elements := {_, {ok, Elements}}}})
  when is_binary(Bssid), is_binary(Ssid), is_integer(Channel), is_integer(Signal), is_integer(Noise),
       is_integer(Beacon), is_integer(Capability), is_list(Rates), is_binary(Elements) ->
    {ok, [left(essid(Ssid), ?SSID_COLUMN), <<"  ">>, erx_text:escape_field(Bssid), <<"  ">>,
          right(integer_to_binary(Channel), 3), <<"  ">>, right(integer_to_binary(max_rate(Rates)), 3),
          <<"M ">>, right(integer_to_binary(Signal), 4), $:, left(integer_to_binary(Noise), 4), $\s,
          right(integer_to_binary(Beacon), 4), $\s, left(cut(caps(Capability), 4), 4),
          tags(Elements), $\n]};
row(_Record) ->
    short.

%% copy_essid's text of an SSID (ifieee80211.c:3671-3702): ssid_text/1's, cut to the
%% column, 29 characters and `...`, past it.
essid(Ssid) ->
    Text = ssid_text(Ssid),
    case byte_size(Text) > ?SSID_COLUMN of
        true -> <<(binary:part(Text, 0, ?SSID_COLUMN - 3))/binary, "...">>;
        false -> Text
    end.

%% getmaxrate: the highest rate without its basic-rate bit, halved, in Mbit/s; 0 for none,
%% as FreeBSD's -1 / 2 comes to (ifieee80211.c:2604-2614).
max_rate(Rates) ->
    lists:max([0 | [Rate band ?ERX_IEEE80211_RATE_VAL || Rate <- Rates, is_integer(Rate)]]) div 2.

%% getcaps' letters of a capability field.
caps(Capability) ->
    << <<Letter>> || {Bit, Letter} <- ?CAPS, Capability band Bit =/= 0 >>.

%% The tag of each element printies names without -v, one space before each; none for a
%% list that does not walk.
tags(Elements) ->
    case erx_wifi_elements:walk(Elements) of
        {ok, Walked} -> [tag(Element) || Element <- Walked];
        {error, _Malformed} -> []
    end.

%% A vendor element by its OUI and type, WME's only for its information or parameter
%% subtype and a body of six bytes or more (ifieee80211.c:3752-3787); an extension element
%% by the extension ids printexties names (:3850-3871); any other by its id of
%% ieee80211_eid.
tag({?ERX_IEEE80211_EID_VENDOR, <<Selector:32, Subtype, _Version, _/binary>>})
  when Selector =:= ?ERX_IEEE80211_VENDOR_IE_WME ->
    case Subtype =:= ?ERX_IEEE80211_WME_INFO_SUBTYPE orelse Subtype =:= ?ERX_IEEE80211_WME_PARAM_SUBTYPE of
        true -> named(ieee80211_vendor_ie, Selector);
        false -> []
    end;
tag({?ERX_IEEE80211_EID_VENDOR, <<Selector:32, _/binary>>}) when Selector =/= ?ERX_IEEE80211_VENDOR_IE_WME ->
    named(ieee80211_vendor_ie, Selector);
tag({?ERX_IEEE80211_EID_VENDOR, _Short}) ->
    [];
tag({?ERX_IEEE80211_EID_EXTENSION, <<Extension, _/binary>>}) ->
    case lists:member(Extension, ?EXT_TAGS) of
        true -> named(ieee80211_eid_ext, Extension);
        false -> []
    end;
tag({Id, _Body}) ->
    named(ieee80211_eid, Id).

%% A member's name of the ABI enum Enum in upper case, FreeBSD's tag, after a space.
named(Enum, Value) ->
    case erx_abi_enums:name(Enum, Value) of
        {ok, Name} -> [$\s, string:uppercase(atom_to_binary(Name))];
        error -> []
    end.

%% Text cut to Width bytes, printf's precision.
cut(Text, Width) ->
    binary:part(Text, 0, min(byte_size(Text), Width)).

%% Text padded with spaces to at least Width bytes, on the right as `%-Ns`, on the left as
%% `%Ns`; printf never cuts a text to its width.
left(Text, Width) ->
    [Text, lists:duplicate(max(0, Width - byte_size(Text)), $\s)].

right(Text, Width) ->
    [lists:duplicate(max(0, Width - byte_size(Text)), $\s), Text].
