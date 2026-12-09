%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wpa_admin_facet).
-moduledoc """
The `wpa_admin` facet (docs/design-wifi.md, "Credentials", "Where the holder runs";
abi/services/wifi.txt): the administrator's way to the development key holder,
erx_wifi_keys_dev, from root's session, whose `wlankey` sends `set` with the PMK and
SAE's hashed values it derived there, or `forget`. No passphrase reaches it.

The mint (start_link/0) is a process of its own below `erx_wifi_top`, started by the
boot script, since it names itself the service's mint with erx_facet:provide/2, which
init's ready report ends. For each configured grant the domain service sends, in the
system domain's envelope, it starts a facet bound to the grantee, which ends with the
mint and with this domain's connection to the grantee. It refuses a grant to the system
domain, whose shell runs no `wlankey`.

The facet checks nothing of a request's shape: admit/3 forwards it as the holder's
administrator operation, `{wpa_admin, Request}`, so the holder's core, the one check of
every request (erx_wpa_holder:request/2), refuses a station operation, or anything else,
with `badarg`, and a station's `wpa_key` is never reached from here. It finds the holder
by its registered name at each request, refusing `unavailable` while none runs, as while
the holder waits for the domain's `wifi/` tree. The facet's process holds a set's PMK and
hashed values in transit, so it is `sensitive`, as the holder is, and a crash dump of the
domain leaves out its state, messages and stack.

The facet has no operation/1: its manifest row says `operations none`, as a configured
domain's service does, and the holder decides what passes.
""".

-behaviour(erx_facet).

-export([start_link/0]).
-export([mint_init/1]).
-export([init/1, admit/3]).

-doc """
Starts the mint of `wpa_admin`, linked to the caller, `erx_wifi_top`, and names it the
service's mint with erx_facet:provide/2 before it returns, so before init's ready report.
""".
-spec start_link() -> {ok, pid()}.
start_link() ->
    proc_lib:start_link(?MODULE, mint_init, [self()]).

-doc false.
mint_init(Parent) ->
    ok = erx_facet:provide(wpa_admin, self()),
    proc_lib:init_ack(Parent, {ok, self()}),
    mint(erx_kernel_records:system_domain()).

mint(System) ->
    receive
        {erx_origin, System, {erx_facet_mint, Tag, wpa_admin, Grantee, Principal, Limits}}
          when is_integer(Tag), Tag > 0, is_integer(Grantee), Grantee > 0, is_binary(Principal), is_map(Limits) ->
            _ = erx_facet:minted(Tag, grant(System, Grantee, Limits)),
            mint(System);
        _Other ->
            mint(System)
    end.

%% The facet for Grantee, over this domain's connection to it, or the refusal.
grant(System, System, _Limits) ->
    {error, eperm};
grant(_System, Grantee, Limits) ->
    case erx_connections:connection(Grantee) of
        {ok, Connection} ->
            erx_facet:start(?MODULE, Limits#{grantee => Grantee, ends_with => [Connection, self()]}, #{});
        {error, _} = Error ->
            Error
    end.

-doc false.
-spec init(erx_facet:grant()) -> {ok, #{}}.
init(_Grant) ->
    process_flag(sensitive, true),
    {ok, #{}}.

-doc false.
-spec admit(term(), pid(), map()) ->
          {forward, pid(), erx_wpa_holder:request(), map()} | {refuse, unavailable, map()}.
admit(Request, _From, State) ->
    case whereis(erx_wifi_keys_dev) of
        undefined -> {refuse, unavailable, State};
        Holder -> {forward, Holder, {wpa_admin, Request}, State}
    end.
