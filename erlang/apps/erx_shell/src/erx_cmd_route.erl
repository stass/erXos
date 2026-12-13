%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_route).
-moduledoc """
`route [-n] add|delete|get [-net|-host] destination [gateway]`: adds, deletes and names
the IPv4 routes of the network stack, as FreeBSD's route(8) does for its static routes
(sbin/route/route.c; docs/design-network-stack.md, "Routes root adds").

`add` and `delete` write one line to `ctl` of the `network` tree under `/svc`, through
erx_svc_client, in the tree's canonical form (`add A.B.C.D/LEN GATEWAY`,
`delete A.B.C.D/LEN [GATEWAY]`), and print route(8)'s line for the outcome: `add host
1.1.1.1: gateway 192.168.9.1` and status 0 on success, and on a refusal that line, `: `
and the reason, status 1 (route.c:1081-1145). As route(8) does, the line names the
destination as it was typed up to any `/LEN`, since route(8) cuts its argument there
(route.c:1335), and the gateway as typed. `get` (and its other name, `show`) asks the
`net` grant's `{route, Dst}` and prints the route it chose in route(8)'s layout
(route.c:1799-1839), less `fib` and the metrics line, which erXos does not keep.

A destination is a four-part dotted IPv4 address, `default`, or for `add` and `delete`
an address with `/LEN`, 0 to 32, its host bits cleared as FreeBSD's table clears them.
One without `/LEN` is a host, `-host` included; one with it a network, `-net` included,
and `-net` without `/LEN` or `-host` with it is a usage error, since FreeBSD's classful
guess is refused rather than reproduced. A name, classful shorthand such as `10.1`, or a
gateway that is no four-part address is `route: bad address: X`, status 68 (EX_NOHOST,
route.c:1339, :1373), and a length off 0 to 32 `route: bad mask length: N`, 68
(route.c:1341-1342). The commands and modifiers route(8) has and erXos does not
(`change`, `flush`, `monitor`, `-fib`, `-iface`, `-inet6`, the metric and flag
modifiers, the flags `-d`, `-q`, `-t` and `-v`, and the others in `?UNSUPPORTED`) are `route: WORD: not supported`, status 64
(EX_USAGE). `-n` prints `0.0.0.0` where route(8) prints `default`; no name is ever
resolved, so the two differ only there. `-4` and `-inet` name the one family there is.

The refusals the tree answers print FreeBSD's reasons (docs/design-network-stack.md,
"Refusals"): `enetunreach` "Network is unreachable", `einval` "Invalid argument",
`eexist` "route already in table", `esrch` "not in table", `ebusy` "entry in use",
`enospc` "No space left on device", and an answer that was lost (`unknown`, at the 2 s
deadline or when the network domain ended mid-write) "outcome unknown": the write is
never made again, since it may have taken effect. A session without the tree, or a
network domain restarting, is `route: /svc/network/ctl: not served in this session`,
status 1. A `get` that no route reaches is `route: route has not been found`, status
255, route(8)'s `exit(-1)`; one the grant cannot answer prints the network stack's
reason, status 255 too.

Authority. `route` declares `net`, for `get`, with `-erx_needs`, and the `network` tree,
for `add` and `delete`, with `-erx_needs_some` (docs/design-shell.md, "Interfaces"): the
shell checks the tree before no `route`, so `get` runs in a session without it, a
user's, and `add` and `delete` there reach no tree and report `not_serving` themselves,
as above. The interface name a route answer carries is written through the field
escape (erx_text:escape_field/1), although the grant's answer check (erx_sock_admit)
already holds it to letters, digits, `.`, `-` and `_`.

The decisions are pure: parse/1, ctl_line/1, outcome/2 and get_lines/3; run/2 does the
effects, and run/3 takes the write to `ctl` and the grant call as functions, so a test
can stand in for either.
""".
-behaviour(erx_cmd).

-erx_command(route).
-erx_usage("route [-n] add|delete|get [-net|-host] destination [gateway]").
-erx_needs([net]).
-erx_needs_some([network]).

-include("generated/erx_abi.hrl").

-export([run/2]).
-export([run/3, parse/1, ctl_line/1, outcome/2, get_lines/3]).
-export_type([request/0]).

-doc """
What a command line asks for: a change of the table, with the destination and gateway
as typed for its line, or the route a destination takes.
""".
-type request() :: {change, add | delete, change()}
                 | {get, inet:ip4_address(), #{numeric := boolean()}}.
-type change() :: #{prefix := inet:ip4_address(), plen := 0..32, host := boolean(),
                    gateway := inet:ip4_address() | none, dest_text := binary(),
                    gateway_text := binary()}.
-type refusal() :: usage | {unsupported, binary()} | {bad_address, binary()} | {bad_mask, binary()}.

%% route(8)'s commands and modifiers that erXos does not offer (route.c's keywords).
-define(UNSUPPORTED, [<<"change">>, <<"flush">>, <<"monitor">>, <<"-6">>, <<"-inet6">>, <<"-fib">>,
                      <<"-ifp">>, <<"-ifa">>, <<"-iface">>, <<"-interface">>, <<"-link">>, <<"-netmask">>,
                      <<"-prefixlen">>, <<"-mtu">>, <<"-hopcount">>, <<"-expire">>, <<"-recvpipe">>,
                      <<"-sendpipe">>, <<"-ssthresh">>, <<"-rtt">>, <<"-rttvar">>, <<"-weight">>,
                      <<"-lock">>, <<"-lockrest">>, <<"-blackhole">>, <<"-reject">>, <<"-static">>,
                      <<"-nostatic">>, <<"-proto1">>, <<"-proto2">>, <<"-proto3">>, <<"-llinfo">>,
                      <<"-xresolve">>, <<"-sticky">>, <<"-nosticky">>, <<"-sa">>, <<"-genmask">>, <<"-dst">>,
                      <<"-gateway">>, <<"-proxy">>, <<"-d">>, <<"-q">>, <<"-t">>, <<"-v">>]).
-define(EX_NOHOST, <<"68">>).
%% How long a write to ctl waits for its answer before it is `unknown`
%% (docs/design-network-stack.md, "Concurrency and failure").
-define(WRITE_WAIT, 2000).
-define(EX_USAGE, <<"64">>).
-define(FAILED, {error, {reported, <<"1">>}}).
-define(NOT_FOUND, {error, {reported, <<"255">>}}).
%% The flag names route(8) prints, in routeflags' bit order (route.c:1672-1676).
-define(FLAGS, [{up, <<"UP">>}, {gateway, <<"GATEWAY">>}, {host, <<"HOST">>}, {done, <<"DONE">>},
                {static, <<"STATIC">>}]).

%%% The command

-doc false.
run(Args, Ctx) ->
    run(Args, Ctx, #{write => fun(Line) -> erx_svc_client:command(<<"network">>, Line, ?WRITE_WAIT) end,
                     call => fun erx_inet:call/1}).

-doc """
run/2 with the write of one line to the `network` tree's `ctl` (`write`, answering as
erx_svc_client:command/3 does) and the grant call (`call`, as erx_inet:call/1) given.
Each line is written once, whatever its answer.
""".
-spec run([binary()], erx_cmd:ctx(), #{write := fun((binary()) -> term()), call := fun((term()) -> term())}) ->
          ok | {error, usage} | {error, {reported, binary()}}.
run(Args, Ctx, #{write := Write, call := Call}) ->
    case parse(Args) of
        {ok, {change, _Cmd, _Change} = Request} ->
            changed(outcome(Request, Write(ctl_line(Request))), Ctx);
        {ok, {get, Dst, Options}} ->
            got(Dst, Call({route, Dst}), Options, Ctx);
        {error, usage} ->
            {error, usage};
        {error, Refusal} ->
            refused(Refusal, Ctx)
    end.

changed({ok, Line}, Ctx) ->
    erx_cmd:write(Ctx, Line);
changed({refused, Line}, Ctx) ->
    erx_cmd:write(Ctx, Line),
    ?FAILED;
changed(not_serving, Ctx) ->
    erx_cmd:diagnostic(Ctx, <<"route: /svc/network/ctl: not served in this session">>),
    ?FAILED.

got(Dst, {ok, Route}, #{numeric := Numeric}, Ctx) ->
    erx_cmd:write(Ctx, get_lines(Dst, Route, Numeric));
got(_Dst, {error, enetunreach}, _Options, Ctx) ->
    erx_cmd:diagnostic(Ctx, <<"route: route has not been found">>),
    ?NOT_FOUND;
got(_Dst, {error, Reason}, _Options, Ctx) ->
    erx_cmd:report(Ctx, <<"network stack">>, Reason),
    ?NOT_FOUND.

refused({unsupported, Word}, Ctx) ->
    erx_cmd:diagnostic(Ctx, [<<"route: ">>, Word, <<": not supported">>]),
    {error, {reported, ?EX_USAGE}};
refused({bad_address, Text}, Ctx) ->
    erx_cmd:diagnostic(Ctx, [<<"route: bad address: ">>, Text]),
    {error, {reported, ?EX_NOHOST}};
refused({bad_mask, Text}, Ctx) ->
    erx_cmd:diagnostic(Ctx, [<<"route: bad mask length: ">>, Text]),
    {error, {reported, ?EX_NOHOST}}.

%%% The command line

-doc """
The request of command line Args, or why it is refused: a usage error, a command or
modifier erXos does not offer, an address that is no four-part dotted address, or a
prefix length off 0 to 32. Options come first, then the command, then its modifiers
and operands in any order, as route(8) reads them.
""".
-spec parse([binary()]) -> {ok, request()} | {error, refusal()}.
parse(Args) ->
    try
        {Numeric, Rest} = options(Args, false),
        {ok, command(Rest, Numeric)}
    catch
        throw:{route, Refusal} -> {error, Refusal}
    end.

options([<<"-n">> | Rest], _Numeric) -> options(Rest, true);
options([<<"-4">> | Rest], Numeric) -> options(Rest, Numeric);
options([<<"-inet">> | Rest], Numeric) -> options(Rest, Numeric);
options(Args, Numeric) -> {Numeric, Args}.

command([Cmd | Rest], Numeric) when Cmd =:= <<"get">>; Cmd =:= <<"show">> ->
    case words(Rest) of
        {any, [<<"default">>]} -> {get, {0, 0, 0, 0}, #{numeric => Numeric}};
        {any, [Dst]} -> {get, address(Dst), #{numeric => Numeric}};
        _ -> refuse(usage)
    end;
command([<<"add">> | Rest], _Numeric) ->
    case words(Rest) of
        {Kind, [Dst, Gateway]} -> {change, add, change(Kind, Dst, Gateway)};
        _ -> refuse(usage)
    end;
command([<<"delete">> | Rest], _Numeric) ->
    case words(Rest) of
        {Kind, [Dst]} -> {change, delete, change(Kind, Dst, none)};
        {Kind, [Dst, Gateway]} -> {change, delete, change(Kind, Dst, Gateway)};
        _ -> refuse(usage)
    end;
command([Word | _], _Numeric) ->
    unsupported(Word),
    refuse(usage);
command([], _Numeric) ->
    refuse(usage).

%% The kind the modifiers ask for (`host`, `net`, or `any`) and the operands, in order.
words(Words) ->
    lists:foldr(fun(<<"-host">>, {any, Operands}) -> {host, Operands};
                   (<<"-net">>, {any, Operands}) -> {net, Operands};
                   (<<"-inet">>, Acc) -> Acc;
                   (<<"-", _/binary>> = Word, _Acc) -> unsupported(Word), refuse(usage);
                   (Operand, {Kind, Operands}) -> {Kind, [Operand | Operands]}
                end, {any, []}, Words).

unsupported(Word) ->
    case lists:member(Word, ?UNSUPPORTED) of
        true -> refuse({unsupported, Word});
        false -> ok
    end.

change(Kind, Dst, GatewayText) ->
    {Prefix, Plen, Host, DestText} = destination(Kind, Dst),
    {Gateway, Typed} = case GatewayText of
                           none -> {none, <<>>};
                           _ -> {address(GatewayText), GatewayText}
                       end,
    #{prefix => Prefix, plen => Plen, host => Host, gateway => Gateway, dest_text => DestText,
      gateway_text => Typed}.

%% A destination's prefix, length, whether it is a host, and its text as route(8)
%% prints it: up to its `/LEN`.
destination(host, <<"default">>) ->
    refuse(usage);
destination(_Kind, <<"default">>) ->
    {{0, 0, 0, 0}, 0, false, <<"default">>};
destination(Kind, Text) ->
    case binary:split(Text, <<"/">>) of
        [Address] when Kind =/= net -> {address(Address), 32, true, Address};
        [_Address] -> refuse(usage);
        [Address, Len] when Kind =/= host ->
            %% The address is judged before the length, as route(8) does (route.c:1339-1342).
            Prefix = address(Address),
            Plen = plen(Len),
            {masked(Prefix, Plen), Plen, false, Address};
        [_Address, _Len] -> refuse(usage)
    end.

address(Text) ->
    case inet:parse_ipv4strict_address(binary_to_list(Text)) of
        {ok, Address} -> Address;
        {error, einval} -> refuse({bad_address, Text})
    end.

plen(Text) ->
    try binary_to_integer(Text) of
        Len when Len >= 0, Len =< 32 -> Len;
        _ -> refuse({bad_mask, Text})
    catch
        error:badarg -> refuse({bad_mask, Text})
    end.

masked({A, B, C, D}, Plen) ->
    <<Prefix:Plen, _/bitstring>> = <<A, B, C, D>>,
    <<E, F, G, H>> = <<Prefix:Plen, 0:(32 - Plen)>>,
    {E, F, G, H}.

refuse(Refusal) -> throw({route, Refusal}).

%%% The lines

-doc "The line a change writes to the `network` tree's `ctl`, in its canonical form.".
-spec ctl_line({change, add | delete, change()}) -> binary().
ctl_line({change, Cmd, #{prefix := Prefix, plen := Plen, gateway := Gateway}}) ->
    Via = case Gateway of
              none -> [];
              _ -> [$\s, inet:ntoa(Gateway)]
          end,
    iolist_to_binary([atom_to_binary(Cmd), $\s, inet:ntoa(Prefix), $/, integer_to_binary(Plen), Via, $\n]).

-doc """
What route(8) prints for a change whose write answered Answer: its line on success, the
line and the reason on a refusal, and `not_serving` where no `network` tree answers.
""".
-spec outcome({change, add | delete, change()}, term()) -> {ok | refused, binary()} | not_serving.
outcome(_Request, not_serving) ->
    not_serving;
outcome({change, Cmd, #{host := Host, dest_text := Dest, gateway_text := Gateway}}, Answer) ->
    Line = [atom_to_binary(Cmd), $\s, case Host of true -> <<"host">>; false -> <<"net">> end, $\s, Dest,
            case Gateway of <<>> -> []; _ -> [<<": gateway ">>, Gateway] end],
    case Answer of
        ok -> {ok, iolist_to_binary([Line, $\n])};
        _ -> {refused, iolist_to_binary([Line, <<": ">>, reason(Answer), $\n])}
    end.

%% route(8)'s words for the errnos it names, and strerror(3)'s for the others the tree
%% answers (route.c:1115-1140).
reason(unknown) -> <<"outcome unknown">>;
reason({error, esrch}) -> <<"not in table">>;
reason({error, ebusy}) -> <<"entry in use">>;
reason({error, eexist}) -> <<"route already in table">>;
reason({error, enetunreach}) -> <<"Network is unreachable">>;
reason({error, einval}) -> <<"Invalid argument">>;
reason({error, enospc}) -> <<"No space left on device">>;
reason({error, Reason}) -> erx_cmd:format_error(Reason).

-doc """
`route get`'s lines for destination Dst and the route the grant answered: `route to`,
`destination`, `mask` for a network route, `gateway` for a route through one,
`interface` and `flags`, `default` standing for 0.0.0.0 unless Numeric.
""".
-spec get_lines(inet:ip4_address(), map(), boolean()) -> iodata().
get_lines(Dst, #{prefix := Prefix, plen := Plen, gateway := Gateway, ifname := Ifname, source := Source},
          Numeric) ->
    Host = Plen =:= 32,
    [<<"   route to: ">>, name(Dst, Numeric), $\n,
     <<"destination: ">>, name(Prefix, Numeric), $\n,
     [[<<"       mask: ">>, name(masked({255, 255, 255, 255}, Plen), Numeric), $\n] || not Host],
     [[<<"    gateway: ">>, inet:ntoa(Gateway), $\n] || Gateway =/= none],
     <<"  interface: ">>, erx_text:escape_field(Ifname), $\n,
     <<"      flags: ">>, flags(#{up => true, gateway => Gateway =/= none, host => Host, done => true,
                                  static => Source =:= static orelse Source =:= manual}), $\n].

name({0, 0, 0, 0}, false) -> <<"default">>;
name(Address, _Numeric) -> inet:ntoa(Address).

%% printb's form: the names of the flags set, in bit order, between angle brackets.
flags(Set) ->
    [$<, lists:join($,, [Name || {Flag, Name} <- ?FLAGS, maps:get(Flag, Set)]), $>].
