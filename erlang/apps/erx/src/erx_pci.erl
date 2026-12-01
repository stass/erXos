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
PCIe function, and each call is `ok` without a request. Every way the facet fails,
its refusal, its end, its deadline or its absence, is one `{error, {pci, Reason}}`,
which the driver's bring-up returns as its failure.
""".

-export([open/1, master/1]).

%% How long a `pci` facet call may take: the PCIe domain plans and writes one function.
-define(TIMEOUT_MS, 5000).

-doc "Opens the function the spec places: it decodes and masters nothing.".
-spec open(map()) -> ok | {error, {pci, term()}}.
open(Spec) -> request(Spec, open).

-doc "Lets the function the spec places master the bus, after its driver's reset.".
-spec master(map()) -> ok | {error, {pci, term()}}.
master(Spec) -> request(Spec, master).

request(#{place := Place}, Request) ->
    case erx:cap(pci) of
        Facet when is_pid(Facet) -> call(Facet, {Request, Place});
        undefined -> {error, {pci, no_facet}}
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
