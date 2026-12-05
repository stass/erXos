%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erXos's erx_inspector as the host tests of the shell's commands see it: a
%% domain that holds no inspect facet, so every query is answered `no_facet`,
%% as erx_inspector:route/4 answers one outside the system domain, unless a
%% test has set the persistent term `erx_inspector` to a fun from a path to
%% the answer its facet would give, and `erx_inspector_entries` likewise for
%% the entries of a listing. It stands for the facet's whole answer: where the
%% system domain's query worker sends a query (a served path to the serving
%% domain's agent, for a record and a listing's entries alike) is not tested
%% through it, but by erx_inspect_worker_tests over that worker.

-module(erx_inspector).

-export([inspect/1, inspect/2, entries/1, overview/0, proc_id/1, is_system_runtime/0]).

inspect(Path) -> inspect(Path, #{}).

inspect(Path, _Options) -> (persistent_term:get(erx_inspector, fun(_) -> {error, no_facet} end))(Path).

entries(Path) -> (persistent_term:get(erx_inspector_entries, fun(_) -> {error, no_facet} end))(Path).

overview() -> [{[], inspect([])}, {[processes], entries([processes])}].

proc_id(Pid) ->
    [_Node, Number, Serial] = string:lexemes(pid_to_list(Pid), "<.>"),
    {pid, 4, list_to_integer(Number), list_to_integer(Serial)}.

%% Outside the system domain, as the domain this stand-in is.
is_system_runtime() -> false.
