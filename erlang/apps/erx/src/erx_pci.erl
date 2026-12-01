%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_pci).
-moduledoc """
The holder's side of the domain's `pci` facet (docs/design-virtio-pci.md, "The
drivers"; docs/design-pcie.md, "Who programs what, and when"), the one client of
the protocol every driver of a PCIe function speaks.

A driver calls open/1 before it opens its record, so the function decodes its
BARs and masters nothing while the driver resets it, and master/1 once its
negotiation answers `reset`, so the function reads and writes memory only after
its reset. A spec without a `place`, a device the firmware's tree names, is no
PCIe function, and each call is `ok` without a request.

The domain's `pci` grant arrives after its ready answer (docs/design-system.md,
"Waiting for a grant"), so a bring-up can ask before the registry holds the facet:
each call takes it through the registry wait, erx_facets:await/3, for at most
GRANT_WAIT_MS, in this one place for every driver. Every way the facet fails, its
refusal, its end, its deadline, or no grant by the wait's deadline (`no_facet`), is
one `{error, {pci, Reason}}`, which the driver's bring-up returns as its failure.
""".

-export([open/1, master/1]).

-include("generated/erx_abi.hrl").

%% How long a `pci` facet call may take: the PCIe domain plans and writes one function.
-define(TIMEOUT_MS, 5000).
%% How long a call waits for the domain's grant to reach its registry: what the block
%% transport's call timeout, blk_call_timeout_ms, which the storage domain's first `info`
%% waits on while the block driver's bring-up runs, leaves after the bring-up's two facet
%% calls and one more facet call's time for its device steps: 15 s of 30 s. Every driver
%% of a PCIe function shares the wait, the block driver's being the tightest bound.
-define(GRANT_WAIT_MS, (?ERX_BLK_CALL_TIMEOUT_MS - 3 * ?TIMEOUT_MS)).

-doc "Opens the function the spec places: it decodes and masters nothing.".
-spec open(map()) -> ok | {error, {pci, term()}}.
open(Spec) -> request(Spec, open).

-doc "Lets the function the spec places master the bus, after its driver's reset.".
-spec master(map()) -> ok | {error, {pci, term()}}.
master(Spec) -> request(Spec, master).

request(#{place := Place}, Request) ->
    case erx_facets:await(pci, none, ?GRANT_WAIT_MS) of
        {ok, Facet} -> call(Facet, {Request, Place});
        %% No grant by the deadline, or a runtime that is no node and is granted nothing.
        NotGranted when NotGranted =:= timeout; NotGranted =:= {error, noproc} -> {error, {pci, no_facet}}
    end;
request(_Spec, _Request) ->
    ok.

%% A facet that does not answer in time, has ended, or answers neither ok nor {error, _}
%% refuses the call as one that answers {error, _} does, so the driver fails through its
%% one path.
call(Facet, Call) ->
    try gen_server:call(Facet, Call, ?TIMEOUT_MS) of
        ok -> ok;
        {error, Reason} -> {error, {pci, Reason}};
        Other -> {error, {pci, {answer, Other}}}
    catch
        exit:{Reason, {gen_server, call, _}} -> {error, {pci, Reason}}
    end.
