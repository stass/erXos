%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_storage_sup).
-moduledoc """
The storage domain's supervisor (docs/design-storage.md, "Read-write storage").
Its children, all permanent under a restart intensity of 0, so the end of
any ends this supervisor and erx_storage, a permanent application, and so
the node and the storage domain:

* the block driver's supervisor, erx_blk_sup, first, so the block service
  holds the boot medium's windows before any child below starts; erx_blk is
  a library application, and this is where the storage domain starts the
  block driver;
* the mint of storage_ctl, the driver-control facet through which the system
  domain stops, starts or restarts the block driver under that supervisor
  (erx_driver_ctl). The domain service holds the mint until the domain ends;
* `/data`, erXos's F2FS on the block driver's data window (erx_storage_data),
  which its holder mounts after its start. The domain service's restart
  mounts `/data` afresh;
* the `system` tree, the booted slot's system partition, served as
  `system_service` by its mint, whose preparer asks for the block service's
  `system` window and mounts the tree once on it in its own process
  (erx_storage_system:start_mint/0; docs/design-storage.md, "The `system`
  tree"). A boot whose block service names no `system` window has no tree,
  and every grant of it ends. The domain service's restart mounts the tree afresh;
* the `login_keys` tree, root's login keys from the record volume, served as
  `login_keys_service` by its mint, whose mount only starts the tree's holder,
  which reads the volume in a reader of its own, so neither this supervisor's
  start nor the mint waits for the medium (erx_storage_login_keys:start_mint/0;
  docs/design-ssh.md, "Root's login keys on the medium"). A boot whose block
  service names no `record_volume` window has no tree, and every grant of it
  ends; a restart reads the medium again when `root` is next asked for.

* the mint of `wifi_sdio`, whose facets carry the WiFi domain's requests to the
  SDIO host that erx_blk_sup starts for the legacy controller
  (erx_sdio:start_mint/0; docs/design-wifi.md, "The `sdio` interface"). A facet
  finds the host by name at each request, so a restart of the host under
  erx_sdio_sup leaves the mint and its facets in place.

The `system`, `login_keys` and `wifi_sdio` mints start when the domain's declaration
names their services (erx_serves), as the data trees' do, so the ready
report names no service the row does not declare, whatever the block
service later serves.

No child's start waits on the device (docs/design-recovery.md, "Restarts are
paced"): the block driver brings it up after its start, and every mount or read
of a window runs in a child's own process after the child has started, so the
domain's ready answer, after which its grants arrive, waits on none of them.
""".
-behaviour(supervisor).

-include("generated/erx_abi.hrl").

-export([start_link/0]).
-export([init/1]).

-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-doc false.
init([]) ->
    %% The units this domain holds, by their manifest names, and their driver processes.
    Units = #{block => {erx_blk_sup, erx_blk}},
    Block = #{id => erx_blk_sup,
              start => {erx_blk_sup, start_link, []},
              restart => permanent,
              shutdown => infinity,
              type => supervisor,
              modules => [erx_blk_sup]},
    Control = #{id => storage_ctl,
                start => {erx_driver_ctl, start_mint, [storage_ctl, Units]},
                restart => permanent,
                shutdown => brutal_kill,
                type => worker,
                modules => [erx_driver_ctl]},
    Data = #{id => erx_storage_data,
             start => {erx_storage_data, start_link, []},
             restart => permanent,
             shutdown => infinity,
             type => supervisor,
             modules => [erx_storage_data]},
    System = #{id => system,
               start => {erx_storage_system, start_mint, []},
               restart => permanent,
               shutdown => brutal_kill,
               type => worker,
               modules => [erx_fs_mint, erx_storage_system]},
    LoginKeys = #{id => login_keys,
                  start => {erx_storage_login_keys, start_mint, []},
                  restart => permanent,
                  shutdown => brutal_kill,
                  type => worker,
                  modules => [erx_fs_mint, erx_storage_login_keys]},
    Sdio = #{id => wifi_sdio,
             start => {erx_sdio, start_mint, []},
             restart => permanent,
             shutdown => brutal_kill,
             type => worker,
             modules => [erx_sdio]},
    Served = [Mint || {Service, Mint} <- [{{<<"system">>, ?ERX_SERVICE_FILES}, System},
                                          {{<<"login_keys">>, ?ERX_SERVICE_FILES}, LoginKeys},
                                          {{<<"wifi_sdio">>, ?ERX_SERVICE_SDIO}, Sdio}],
                      lists:member(Service, erx_serves:declared())],
    {ok, {#{strategy => one_for_one, intensity => 0, period => 1}, [Block, Control, Data | Served]}}.
