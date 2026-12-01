%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The domain's `pci` grant as host tests play it (docs/design-system.md, "Waiting for a
%% grant"): grant/1 installs a facet in the registry as the domain's connection agent
%% installs it, and agent/0 registers a stand-in agent that answers erx_facets:changed/1 once
%% the registry's generation is past the one asked about, so erx_facets:await/3, which
%% erx_pci waits through, sees a grant installed after the wait began. Without the agent
%% the runtime is no node and await/3 answers at once.
-module(erx_pci_grant).

-include("generated/erx_abi.hrl").

-export([agent/0, grant/1, clear/0]).

-doc "Registers the stand-in connection agent; clear/0 ends it.".
-spec agent() -> pid().
agent() ->
    Agent = spawn(fun waiters/0),
    true = register(erx_connections, Agent),
    Agent.

-doc "Installs Facet as the domain's `pci` facet.".
-spec grant(pid()) -> ok.
grant(Facet) ->
    erx_facets:install(#{pci => {?ERX_SERVICE_PCI, Facet}}).

-doc "Empties the registry and ends the stand-in agent, if any.".
-spec clear() -> ok.
clear() ->
    _ = persistent_term:erase({erx, facets}),
    case whereis(erx_connections) of
        undefined ->
            ok;
        Agent ->
            Ref = monitor(process, Agent),
            exit(Agent, kill),
            receive {'DOWN', Ref, process, Agent, _} -> ok end
    end.

waiters() ->
    receive
        {'$gen_call', From, {changed, Generation}} ->
            spawn(fun() -> changed_after(From, Generation) end),
            waiters()
    end.

changed_after(From, Generation) ->
    case erx_facets:generation() > Generation of
        true -> gen:reply(From, ok);
        false -> timer:sleep(5), changed_after(From, Generation)
    end.
