%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The collector of the service probe, which the route suite's schema
%% (test/host/erx_inspector_test.rb, ROUTE_PATHS) declares at [svc, probe] and
%% the suite's view names the system domain as serving: erx_inspector finds it
%% by the service's name, erx_NAME_records, as it finds every service's
%% collector (docs/design-service-namespace.md, "Who reports a service's
%% state").
-module(erx_probe_records).

-export([collect/1, entries/1]).

collect([svc, probe] = Path) ->
    erx_schema:validate_record(#{schema => erx_schema:schema(), path => Path, kind => probe, id => probe,
                                 attrs => #{level => {service, {ok, 1}}, secret => {service, {ok, 2}}},
                                 children => []}).

entries(_Path) ->
    {error, unsupported}.
