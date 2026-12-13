%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_inet).
-moduledoc """
The client side's one path to the grant, and the domain's resolver loader
(docs/design-network-stack.md, "Modules", "Answers from the grant", "Name resolution").

**The path to the grant.** call/1 finds the grant through the `erx_net_client`
application's `grant` key, an `{M, F, A}` that answers `{ok, Grant, Origin}` or
`{error, Reason}`, calls it, and answers what erx_sock_admit:answer/3 rebuilt from the
grant's reply. The key has no default: a domain whose startup sets none, one granted no
network, has no grant, and every call answers `{error, eacces}` without asking anything
(docs/design-network-stack.md, "The grant"). This module alone reads the key and exports
no grant pid, so every answer of the grant passes the check before program code sees it;
both are build
checks. The call waits with the timeout `infinity`, as every call of the stack does:
its monitor ends the wait when the grant ends, which answers `{error, closed}`, and an
open's own timeout is the socket's to enforce. An answer that fails the check is
`{error, badarg}` and one line in the log naming the operation and the check, never
the term.

**Exposing.** A socket the network domain starts may link to its socket process, which
a pid handed to another domain does not allow (docs/design-domains.md, "Exports"), so
expose/1 exposes the calling socket process to the grant's domain with `send` and `link`,
trapping its exits first: open/1 calls it for the opener of a listener, before the grant
starts the listener, and an accept's socket process calls it as it starts (erx_gen_tcp).

**Loading.** The loader, the process that keeps inet_db's name servers and search list
those of the grant's `resolver` operation as dhclient-script keeps resolv.conf the
lease's, sends the grant `watch_resolver` through the same path. The grant answers its
resolver and makes the loader its subscriber, so each later change arrives as
`{erx_net_resolver, Grant, Answer}`, bare from a grant of the loader's own domain and
in the envelope `{erx_origin, D, Msg}` from a grant of domain `D`; erx_sock_admit:change/3
takes the envelope off and checks the answer against the grant and the origin it was
found with. Every answer, the first and each change, is loaded by load/1 once it passes;
one that fails is dropped and the previous one stays. The loader watches the grant it
found, whatever its first answer, and looks for a grant again only when it finds none
or the grant ends: after a second, doubling the wait up to thirty seconds. A domain
without a grant keeps inet_db as it is, and one without a `grant` key starts no loader.

load/1 puts the answer in place of resolv.conf: it empties inet_db's `resolv_conf`, so
inet_db stops checking a file that erXos does not have and would clear the name servers
on finding it missing; `nameservers` and `search` replace inet_db's; and `dns` joins the
lookup methods after the ones there, so the hosts file still comes first.

**Checking.** resolver_config/1 is the resolver reply type's check, which
erx_sock_admit applies: a map of exactly `nameservers`, at most three `{Ip, 53}` with an
IPv4 address, and `search`, at most six entries; anything else refuses the whole
answer. Each search entry is checked alone by the one host-name rule's search-domain
check, erx_host_name:domain/1 (one trailing dot allowed and dropped). An entry that
fails is dropped and the rest of the answer, its name servers included, is loaded.
""".

-behaviour(gen_server).

-export([call/1, open/1, expose/1, start_link/0, resolver_config/1, load/1, getifaddrs/0, ifaddrs/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-export_type([request/0, resolver/0]).

-define(MAXNS, 3).
-define(MAXDNSRCH, 6).
-define(DNS_PORT, 53).
-define(RETRY_FIRST, 1000).
-define(RETRY_MOST, 30000).
-define(IS_BYTE(X), (is_integer(X) andalso X >= 0 andalso X =< 255)).

-type resolver() :: #{nameservers := [{inet:ip4_address(), 53}], search := [string()]}.

-doc "A request of the grant, each operation's as the grant takes it.".
-type request() :: {tcp_connect, inet, inet:ip4_address(), inet:port_number(), [term()], timeout()}
                 | {udp_open, inet, any | inet:ip4_address(), inet:port_number(), [term()]}
                 | {tcp_listen, inet, any | inet:ip4_address(), inet:port_number(), [term()]}
                 | {icmp_open, inet, any | inet:ip4_address()}
                 | {route, inet:ip4_address()}
                 | interfaces
                 | resolver
                 | watch_resolver.

-doc """
Calls the grant with `Request` and answers its reply as erx_sock_admit admitted it: an
open's `{ok, Pid}`, the interfaces' `{ok, [map()]}`, a route's `{ok, map()}`, a resolver's
`{ok, resolver()}`, or `{error, Reason}`.
""".
-spec call(request()) -> {ok, pid() | [map()] | map() | resolver()} | {error, term()}.
call(Request) ->
    case find() of
        {ok, Grant, _Origin} -> ask(Grant, Request);
        {error, _} = Error -> Error
    end.

-doc """
inet:getifaddrs/0 on erXos (docs/design-runtime.md, edit 54): the grant's `interfaces`
answer, checked as call/1 checks every answer, in the shape stock's getifaddrs/0 gives
(ifaddrs/1); a domain without a grant answers `{error, eacces}`.
""".
-spec getifaddrs() -> {ok, [{string(), [{atom(), term()}]}]} | {error, term()}.
getifaddrs() ->
    case call(interfaces) of
        {ok, Interfaces} -> {ok, ifaddrs(Interfaces)};
        {error, _} = Error -> Error
    end.

-doc """
The interfaces the grant's `interfaces` operation answers, as stock's getifaddrs/0 lists
them: each by its name as a string, its flags first, then each address with its netmask
and, where the record has one, its broadcast address, and an Ethernet interface's
link-layer address last. An interface is `up` once the stack holds it, `running` while
its link is up, and the loopback interface, the one without a link-layer address, is
`loopback` where every other is `broadcast` and `multicast`, as FreeBSD's ifconfig
flags them.
""".
-spec ifaddrs([map()]) -> [{string(), [{atom(), term()}]}].
ifaddrs(Interfaces) ->
    [{binary_to_list(Name), [{flags, if_flags(If)} | [Opt || Addr <- Addrs, Opt <- addr_opts(Addr)]] ++ hwaddr(Lladdr)}
     || #{name := Name, lladdr := Lladdr, addrs := Addrs} = If <- Interfaces].

if_flags(#{lladdr := Lladdr, link := Link}) ->
    Kind = case Lladdr of
               none -> [loopback];
               _ -> [broadcast]
           end,
    Running = [running || Link =:= up],
    Multicast = [multicast || Lladdr =/= none],
    [up | Kind] ++ Running ++ Multicast.

addr_opts(#{addr := Addr, plen := Plen} = Entry) ->
    [{addr, Addr}, {netmask, netmask(tuple_size(Addr), Plen)}] ++
        [{broadaddr, Broadcast} || #{broadcast := Broadcast} <- [Entry]].

%% The prefix length's mask, as an address tuple of the address's size: four bytes for
%% IPv4, eight 16-bit words for IPv6.
netmask(4, Plen) -> mask(32, 8, Plen);
netmask(8, Plen) -> mask(128, 16, Plen).

mask(Bits, Width, Plen) ->
    list_to_tuple([Part || <<Part:Width>> <= <<(bnot ((1 bsl (Bits - Plen)) - 1)):Bits>>]).

hwaddr(none) -> [];
hwaddr(Lladdr) -> [{hwaddr, binary_to_list(Lladdr)}].

-doc """
Opens a socket as call/1 does, and answers with the socket's pid the origin its grant
was found with (erx_sock_admit:origin()), against which the socket's pushes are checked.
A listener links to its socket process, the caller, as it starts, so a listen first
exposes the caller to the grant's domain (expose/1), and a refused export is the listen's
answer; a connection, a datagram and an echo socket only monitor their socket processes,
and their opens expose nothing.
""".
-spec open(request()) -> {ok, pid(), erx_sock_admit:origin()} | {error, term()}.
open(Request) ->
    maybe
        {ok, Grant, Origin} ?= find(),
        ok ?= expose_opener(Request, Origin),
        {ok, Socket} ?= ask(Grant, Request),
        {ok, Socket, Origin}
    end.

-doc """
Exposes the calling socket process to `Origin`, the domain its grant's messages arrive
from, so that its socket can link to it (erx_net_client_erxos:expose/2). It sets
`trap_exit` first, so a link from that domain can never end the caller, whoever calls
this. Within one domain, `Origin` `local`, a link needs no export: nothing is exposed and
no module of erXos is called. A grant's domain with no connection to this one answers as
a closed socket, as a grant that has ended does (ask/2).
""".
-spec expose(erx_sock_admit:origin()) -> ok | {error, closed | badarg | system_limit}.
expose(local) ->
    ok;
expose(Origin) ->
    process_flag(trap_exit, true),
    case erx_net_client_erxos:expose(self(), Origin) of
        {error, noconnection} -> {error, closed};
        Answer -> Answer
    end.

%% The opens whose socket links to its socket process, the caller: a listener's, as it
%% starts (erx_tcp_listen). This list widens with every socket of the network side that
%% comes to link to its socket process.
expose_opener({tcp_listen, _Family, _Local, _Port, _Opts}, Origin) -> expose(Origin);
expose_opener(_Request, _Origin) -> ok.

%% The `grant` key, read here alone: the {M, F, A} that finds the domain's grant, or
%% `none` where it is unset, as in a domain granted no network. No default stands in for
%% it, so a grant is found only where the domain's startup names how to find it.
key() ->
    case application:get_env(erx_net_client, grant) of
        {ok, {M, F, A}} -> {M, F, A};
        undefined -> none
    end.

%% The grant and its origin, through the `grant` key; without one, every call is
%% `{error, eacces}`, as for a domain whose grant does not allow it.
find() ->
    case key() of
        none ->
            {error, eacces};
        {M, F, A} ->
            case apply(M, F, A) of
                {ok, Grant, Origin} when is_pid(Grant) -> {ok, Grant, Origin};
                {error, _} = Error -> Error
            end
    end.

%% The one call of the grant: the request, then the reply through its admission. Only
%% the call is guarded, so a grant that ends answers as a closed socket and no crash of
%% the check is mistaken for one.
ask(Grant, Request) ->
    Operation = operation(Request),
    try gen_server:call(Grant, Request, infinity) of
        Answer -> admitted(Operation, Grant, Answer)
    catch
        exit:_ -> {error, closed}
    end.

operation(Request) when is_atom(Request) -> Request;
operation(Request) when is_tuple(Request) -> element(1, Request).

admitted(Operation, Grant, Answer) ->
    case erx_sock_admit:answer(Operation, Grant, Answer) of
        {ok, Reply} ->
            Reply;
        {refused, Check} ->
            logger:warning("erx_inet: the grant's answer to ~s fails the ~s check", [Operation, Check]),
            {error, badarg}
    end.

-doc "Starts the resolver loader, registered as `erx_inet`, or answers `ignore` without a `grant` key.".
-spec start_link() -> {ok, pid()} | ignore | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc "Checks the grant's `resolver` answer; the search list comes back as strings, as inet_db takes it.".
-spec resolver_config(term()) -> {ok, resolver()} | {error, badarg}.
resolver_config(#{nameservers := Servers, search := Search} = Answer)
  when map_size(Answer) =:= 2, is_list(Servers), length(Servers) =< ?MAXNS,
       is_list(Search), length(Search) =< ?MAXDNSRCH ->
    case lists:all(fun server/1, Servers) of
        true ->
            Domains = lists:map(fun erx_host_name:domain/1, Search),
            {ok, #{nameservers => Servers, search => [binary_to_list(D) || {ok, D} <- Domains]}};
        false -> {error, badarg}
    end;
resolver_config(_Answer) ->
    {error, badarg}.

server({{A, B, C, D}, ?DNS_PORT}) -> ?IS_BYTE(A) andalso ?IS_BYTE(B) andalso ?IS_BYTE(C) andalso ?IS_BYTE(D);
server(_) -> false.

-doc "Loads a checked answer into inet_db.".
-spec load(resolver()) -> ok.
load(#{nameservers := Servers, search := Search}) ->
    ok = inet_db:res_option(resolv_conf, ""),
    ok = inet_db:res_option(nameservers, Servers),
    ok = inet_db:res_option(search, Search),
    Lookup = inet_db:res_option(lookup),
    case lists:member(dns, Lookup) of
        true -> ok;
        false -> inet_db:res_option(lookup, Lookup ++ [dns])
    end.

%% --- The loader ------------------------------------------------------------------

%% Without a `grant` key the domain has no grant to look for, so no loader runs.
-doc false.
init([]) ->
    case key() of
        none ->
            ignore;
        {_, _, _} ->
            self() ! find,
            {ok, #{grant => none, retry => ?RETRY_FIRST}}
    end.

-doc false.
handle_call(_Request, _From, S) ->
    {reply, {error, badarg}, S}.

-doc false.
handle_cast(_Msg, S) ->
    {noreply, S}.

%% `grant` is `none` or the grant watched, `{Grant, Origin, Monitor}`; it is set before
%% the first answer is asked for, so the grant's end is seen whatever that answer is.
-doc false.
handle_info(find, #{grant := none, retry := Retry} = S) ->
    case find() of
        {ok, Grant, Origin} ->
            Ref = erlang:monitor(process, Grant),
            ok = take(ask(Grant, watch_resolver)),
            {noreply, S#{grant := {Grant, Origin, Ref}, retry := ?RETRY_FIRST}};
        {error, _} ->
            {noreply, again(S#{retry := min(Retry * 2, ?RETRY_MOST)}, Retry)}
    end;
handle_info({'DOWN', Ref, process, _, _}, #{grant := {_, _, Ref}, retry := Retry} = S) ->
    {noreply, again(S#{grant := none}, Retry)};
%% Every other message to a loader that watches a grant is checked as a change of that
%% grant; whatever fails the check, a stray message among them, is dropped.
handle_info(Message, #{grant := {Grant, Origin, _}} = S) ->
    case erx_sock_admit:change(Origin, Grant, Message) of
        {ok, Resolver} -> ok = load(Resolver);
        {refused, _} -> ok
    end,
    {noreply, S};
handle_info(_Message, S) ->
    {noreply, S}.

again(S, After) ->
    _ = erlang:send_after(After, self(), find),
    S.

%% Loads the first answer when it passed; a refusal leaves inet_db as it is.
take({ok, Resolver}) -> load(Resolver);
take({error, _}) -> ok.
