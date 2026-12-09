%%
%% %CopyrightBegin%
%%
%% SPDX-License-Identifier: Apache-2.0
%%
%% Copyright Ericsson AB 1996-2025. All Rights Reserved.
%%
%% Licensed under the Apache License, Version 2.0 (the "License");
%% you may not use this file except in compliance with the License.
%% You may obtain a copy of the License at
%%
%%     http://www.apache.org/licenses/LICENSE-2.0
%%
%% Unless required by applicable law or agreed to in writing, software
%% distributed under the License is distributed on an "AS IS" BASIS,
%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%% See the License for the specific language governing permissions and
%% limitations under the License.
%%
%% Modified by erXos: kernel_sup starts erx_file_sender, the domain's file sender, as a
%% permanent child right before kernel_safe_sup (docs/design-file-requests.md,
%% "Crossings"), and erx_code_agent, the domain's code server, as a
%% permanent child right after kernel_safe_sup (docs/design-live.md, "The code server");
%% kernel_sup starts erx_watchdog right after on_load and the
%% system log's erx_syslog_sup right after it, before user, and
%% kernel_safe_sup makes the domain's file version counter and starts the namespace
%% table's writer, /tmp, /proc, the domain's inspection agent and the process behind
%% the inspect facets and the clock service's erx_clock_sup (an erx_service_sup, as
%% erx_syslog_sup is);
%% start_distribution false starts the local part of distribution alone; and start/2
%% returns only once the domain's connection agent holds the domain's facets
%% (erx_connections:await_facets/0, edit 41 of docs/design-runtime.md), so every
%% application after kernel starts holding them.
%%
%% %CopyrightEnd%
%%

-module(kernel).
-moduledoc false.

-behaviour(supervisor).

%% External exports
-export([start/2, init/1, stop/1]).
-export([config_change/3]).

%%%-----------------------------------------------------------------
%%% The kernel is the first application started.
%%% Callback functions for the kernel application.
%%%-----------------------------------------------------------------
start(_, []) ->
    %% Setup the logger and configure the kernel logger environment
    ok = logger:internal_init_logger(),
    ok = os:internal_init_cmd_shell(),
    case supervisor:start_link({local, kernel_sup}, kernel, []) of
	{ok, Pid} ->
            ok = erl_signal_handler:start(),
            ok = logger:add_handlers(kernel),
            %% erXos: no timer; a domain whose answer never comes is stopped at its
            %% boot timeout (docs/design-startup.md, "The agent report").
            ok = erx_connections:await_facets(),
            {ok, Pid, []};
	Error -> Error
    end.

stop(_State) ->
    ok.

%%-------------------------------------------------------------------
%% Some configuration parameters for kernel are changed
%%-------------------------------------------------------------------
config_change(Changed, New, Removed) ->
    ok = os:internal_init_cmd_shell(),
    do_distribution_change(Changed, New, Removed),
    do_global_groups_change(Changed, New, Removed),
    ok.

%%%-----------------------------------------------------------------
%%% The process structure in kernel is as shown in the figure.
%%%
%%%               ---------------
%%%              | kernel_sup (A)|
%%%	          ---------------
%%%                      |
%%%        ------------------------------------------
%%%       |             |          |        |        |
%%%  <std services>     |    -------------  |  -------------
%%%   (code, [stderr],  |   | erl_dist (A)| | | safe_sup (1)|
%%%    ...)             |    -------------  |  -------------
%%%		        |          |        |        |
%%%                <on_load>  ([net_sup],   | (disk_log, pg,
%%%               (transient)  rpc, global, |  ...)
%%%                            ...)         |
%%%                                         |
%%%                                   <more services>
%%%                                    (file, peer, [user],
%%%                                     [logger], ...)
%%%
%%% The rectangular boxes are supervisors.  All supervisors except
%%% for kernel_safe_sup terminates the entire erlang node if any of
%%% their children dies.  Any child that can't be restarted in case
%%% of failure must be placed under one of these supervisors.  Any
%%% other child must be placed under safe_sup.  These children may
%%% be restarted. Be aware that if a child is restarted the old state
%%% and all data will be lost.
%%%-----------------------------------------------------------------
%%% Callback functions for the kernel_sup supervisor.
%%%-----------------------------------------------------------------

init([]) ->
    SupFlags = #{strategy => one_for_all,
                 intensity => 0,
                 period => 1},

    Config = #{id => kernel_config,
               start => {kernel_config, start_link, []},
               restart => permanent,
               shutdown => 2000,
               type => worker,
               modules => [kernel_config]},

    RefC = #{id => kernel_refc,
             start => {kernel_refc, start_link, []},
             restart => permanent,
             shutdown => 2000,
             type => worker,
             modules => [kernel_refc]},

    Code = #{id => code_server,
             start => {code, start_link, []},
             restart => permanent,
             shutdown => 2000,
             type => worker,
             modules => [code]},

    File = #{id => file_server_2,
             start => {file_server, start_link, []},
             restart => permanent,
             shutdown => 2000,
             type => worker,
             modules => [file, file_server, file_io_server, prim_file]},

    StdError = #{id => standard_error,
                 start => {standard_error, start_link, []},
                 restart => temporary,
                 shutdown => 2000,
                 type => supervisor,
                 modules => [standard_error]},

    OnLoad = #{id => on_load,
               start =>
                   {proc_lib, start_link,
                    [?MODULE, ?FUNCTION_NAME, [on_load]]},
               restart => transient,
               shutdown => 2000,
               type => worker,
               modules => [?MODULE]},

    %% erXos: the machine's watchdog, once on_load has let a module with a NIF load.
    Watchdog = #{id => erx_watchdog,
                 start => {erx_watchdog, start_link, []},
                 restart => permanent,
                 shutdown => brutal_kill,
                 type => worker,
                 modules => [erx_watchdog]},

    %% erXos: the system log's service under erx_syslog_sup, temporary as user is,
    %% so its end is neither restarted nor counted here; its init makes the kernel
    %% log's first take, which must come before user starts the console's driver
    %% (docs/design-log.md, "The kernel's records" and "Service lifetime and restart").
    Syslog = erx_service_sup:child_spec(log),

    %% Must be started before user
    SigSrv = #{id => erl_signal_server,
               start => {gen_event, start_link, [{local, erl_signal_server}]},
               restart => permanent,
               shutdown => 2000,
               type => worker,
               modules => dynamic},

    User = #{id => user,
             start => {user_sup, start, []},
             restart => temporary,
             shutdown => 2000,
             type => supervisor,
             modules => [user_sup]},

    %% erXos: the domain's sender, the one process every file record for an
    %% owner of another domain goes through (design-file-requests.md,
    %% Crossings), ahead of kernel_safe_sup, whose namespace mounts read
    %% through it. Its state is the domain's half of what owners hold for it,
    %% which no restart rebuilds, so its end ends the runtime.
    Sender = #{id => erx_file_sender,
               start => {erx_file_sender, start_link, []},
               restart => permanent,
               shutdown => 2000,
               type => worker,
               modules => [erx_file_sender]},

    SafeSup = #{id => kernel_safe_sup,
                start =>{supervisor, start_link, [{local, kernel_safe_sup}, ?MODULE, safe]},
                restart => permanent,
                shutdown => infinity,
                type => supervisor,
                modules => [?MODULE]},


    %% erXos: the domain's code server, permanent, so its end ends the domain; in a
    %% supervised domain its start returns once the domain's start load is in place, so
    %% every application after kernel starts over it; ignore in the system domain
    %% (docs/design-live.md, "The code server").
    CodeAgent = #{id => erx_code_agent,
                  start => {erx_code_agent, start_link, []},
                  restart => permanent,
                  shutdown => 2000,
                  type => worker,
                  modules => [erx_code_agent]},

    LoggerSup = #{id => logger_sup,
                  start => {logger_sup, start_link, []},
                  restart => permanent,
                  shutdown => infinity,
                  type => supervisor,
                  modules => [logger_sup]},

    Peer = case peer:supervision_child_spec() of
               {ok, PeerSpec} -> [PeerSpec];
               none -> []
           end,

    %% Start the file server early, if possible, so on_load functions
    %% can do file server operations.
    %%
    %% This is a workaround.  The combination of having a remote
    %% file server i.e the file server on a master node, with on_load
    %% functions that uses file operations over the file server,
    %% will not, and cannot work.
    %%
    %% A "proper" solution will have to sort out how code loading
    %% over all code server backends should interact with all
    %% file server backends and nif on_load functions
    %% that need to find a shared object file.
    %%
    case init:get_argument(master) of
        {ok, [[_MasterNode]]} ->
            EarlyFile = [],
            LateFile = [File];
        _ ->
            EarlyFile = [File],
            LateFile = []
    end,

    case init:get_argument(mode) of
        {ok, [["minimal"]|_]} ->
            {ok, {SupFlags,
                  [Code, StdError | EarlyFile] ++
                      [OnLoad, Watchdog, Syslog | LateFile] ++
                      [SigSrv | Peer] ++
                      [User, LoggerSup, Config, RefC, Sender, SafeSup, CodeAgent]}};
        _ ->
            DistChildren =
		%% erXos: start_distribution false leaves out only the carrier's
		%% part, net_sup and dist_ac; rex, global and global_group start as
		%% on a stock node that is not distributed (design-runtime.md,
		%% Configuration).
		case application:get_env(kernel, start_distribution) of
		    {ok, false} -> start_distribution(local);
		    _ -> start_distribution(carrier)
		end,

            InetDb = #{id => inet_db,
                       start => {inet_db, start_link, []},
                       restart => permanent,
                       shutdown => 2000,
                       type => worker,
                       modules => [inet_db]},

            Timer = start_timer(),
            CompileServer = start_compile_server(),

            {ok, {SupFlags,
                  [Code, StdError | EarlyFile] ++
                      [OnLoad, Watchdog, Syslog, InetDb | DistChildren] ++ LateFile ++
                      [SigSrv | Peer] ++
                      [User, LoggerSup, Config, RefC, Sender, SafeSup, CodeAgent] ++
                      Timer ++ CompileServer}}
    end;
init(on_load) ->
    %% Run the on_load handlers for all modules that have been
    %% loaded so far. Running them at this point means that
    %% on_load handlers can safely call some essential kernel processes,
    %% in particular call code:priv_dir/1 or code:lib_dir/1.
    init:run_on_load_handlers(),
    proc_lib:init_ack({ok, self()});
init(safe) ->
    SupFlags = #{strategy => one_for_one,
                 intensity => 4,
                 period => 3600},

    Boot = start_boot_server(),
    DiskLog = start_disk_log(),
    Pg = start_pg(),

    %% erXos: the domain's file version counter, once, before any file server
    %% starts; the namespace table's one writer, before anything mounts
    %% (design-files.md, Building, binding and mounting); then the domain's /tmp
    %% (design-tmp.md, Starting and mounting).
    ok = erx_fs_version:init(),
    Ns = #{id => erx_ns,
           start => {erx_ns, start_link, []},
           restart => permanent,
           shutdown => 2000,
           type => worker,
           modules => [erx_ns]},
    Tmp = #{id => erx_ramfs_sup,
            start => {erx_ramfs_sup, start_link, []},
            restart => permanent,
            shutdown => infinity,
            type => supervisor,
            modules => [erx_ramfs_sup]},
    %% erXos: the domain's /proc, the inspector's tree (design-live.md, The
    %% /proc tree): in every other domain over that domain's inspect facet;
    %% in the system domain over a local query worker at scope all, standing
    %% for the system shell's tree, which the console is to start with the
    %% shell (docs/track, /proc).
    Proc = #{id => erx_procfs,
             start => {erx_procfs, start_link, []},
             restart => permanent,
             shutdown => brutal_kill,
             type => worker,
             modules => [erx_procfs]},

    %% erXos: the domain's inspection agent, which init's ready report names
    %% (design-live.md, The runtime agent); none in the system domain. Temporary:
    %% the domain record keeps the one pid the report named, so a restarted agent
    %% would be one the system domain cannot reach.
    Agent = #{id => erx_inspect_agent,
              start => {erx_inspect_agent, start_link, []},
              restart => temporary,
              shutdown => brutal_kill,
              type => worker,
              modules => [erx_inspect_agent]},

    %% erXos: the process behind every inspect facet, which names itself with
    %% erx_facet:serve/2 before the domain service starts and mints them
    %% (design-live.md, The inspect service); none but in the system domain.
    Inspect = #{id => erx_inspect_srv,
                start => {erx_inspect_srv, start_link, []},
                restart => permanent,
                shutdown => brutal_kill,
                type => worker,
                modules => [erx_inspect_srv]},

    %% erXos: the clock service, the wall clock's one authority, under erx_clock_sup,
    %% the server of clock (erx_facet:serve/2) before the domain service mints the
    %% clock facets, so they outlive the service's restarts; temporary, so a request
    %% that keeps crashing the service ends it and not this supervisor
    %% (design-time.md, Concurrency and failure); none but in the system domain.
    Clock = erx_service_sup:child_spec(clock),

    %% erXos: a session's own tree at /svc/NAME, its runtime's mint of svc, when
    %% its plan's environment word serves is svc (design-app-trees.md, Serving:
    %% erx_svc): before the ready report and before the app's applications, so
    %% the report provides it. Permanent: a restart after the report cannot
    %% provide again and fails, so this supervisor gives up and the session
    %% ends, as a mint's end ends its domain.
    Svc = #{id => erx_svc,
            start => {erx_svc, start_serving, []},
            restart => permanent,
            shutdown => brutal_kill,
            type => worker,
            modules => [erx_svc]},

    {ok, {SupFlags, Boot ++ DiskLog ++ Pg ++ [Ns, Tmp, Proc, Agent, Inspect, Clock, Svc]}}.

start_distribution(Part) ->
    Rpc = #{id => rex,
            start => {rpc, start_link, []},
            restart => permanent,
            shutdown => 2000,
            type => worker,
            modules => [rpc]},

    Global = #{id => global_name_server,
               start => {global, start_link, []},
               restart => permanent,
               shutdown => 2000,
               type => worker,
               modules => [global]},

    DistAC = start_dist_ac(),

    NetSup = #{id => net_sup,
               start => {erl_distribution, start_link, []},
               restart => permanent,
               shutdown => infinity,
               type => supervisor,
               modules => [erl_distribution]},

    GlGroup = #{id => global_group,
                start => {global_group,start_link,[]},
                restart => permanent,
                shutdown => 2000,
                type => worker,
                modules => [global_group]},

    case Part of
        local -> [Rpc, Global, GlGroup];
        carrier -> [Rpc, Global | DistAC] ++ [NetSup, GlGroup]
    end.

start_dist_ac() ->
    Spec = [#{id => dist_ac,
              start => {dist_ac,start_link,[]},
              restart => permanent,
              shutdown => 2000,
              type => worker,
              modules => [dist_ac]}],
    case application:get_env(kernel, start_dist_ac) of
        {ok, true} -> Spec;
        {ok, false} -> [];
        undefined ->
            case application:get_env(kernel, distributed) of
                {ok, _} -> Spec;
                _ -> []
            end
    end.

start_boot_server() ->
    case application:get_env(kernel, start_boot_server) of
        {ok, true} ->
            Args = get_boot_args(),
            [#{id => boot_server,
               start => {erl_boot_server, start_link, [Args]},
               restart => permanent,
               shutdown => 1000,
               type => worker,
               modules => [erl_boot_server]}];
        _ ->
            []
    end.

get_boot_args() ->
    case application:get_env(kernel, boot_server_slaves) of
        {ok, Slaves} -> Slaves;
        _            -> []
    end.

start_disk_log() ->
    case application:get_env(kernel, start_disk_log) of
        {ok, true} ->
            [#{id => disk_log_server,
               start => {disk_log_server, start_link, []},
               restart => permanent,
               shutdown => 2000,
               type => worker,
               modules => [disk_log_server]},
             #{id => disk_log_sup,
               start => {disk_log_sup, start_link, []},
               restart => permanent,
               shutdown => 1000,
               type => supervisor,
               modules => [disk_log_sup]}];
        _ ->
            []
    end.

start_pg() ->
    case application:get_env(kernel, start_pg) of
        {ok, true} ->
            [#{id => pg,
                start => {pg, start_link, []},
                restart => permanent,
                shutdown => 1000,
                type => worker,
                modules => [pg]}];
        _ ->
            []
    end.

start_timer() ->
    case application:get_env(kernel, start_timer) of
        {ok, true} ->
            [#{id => timer_server,
               start => {timer, start_link, []},
               restart => permanent,
               shutdown => 1000,
               type => worker,
               modules => [timer]}];
        _ ->
            []
    end.

start_compile_server() ->
    case application:get_env(kernel, start_compile_server) of
        {ok, true} ->
            [#{id => erl_compile_server,
               start => {erl_compile_server, start_link, []},
               restart => permanent,
               shutdown => 2000,
               type => worker,
               modules => [erl_compile_server]}];
        _ ->
            []
    end.

%%-----------------------------------------------------------------
%% The change of the distributed parameter is taken care of here
%%-----------------------------------------------------------------
do_distribution_change(Changed, New, Removed) ->
    %% check if the distributed parameter is changed. It is not allowed
    %% to make a local application to a distributed one, or vice versa.
    case is_dist_changed(Changed, New, Removed) of
	%%{changed, new, removed}
	{false, false, false} ->
	    ok;
	{C, false, false} ->
	    %% At last, update the parameter.
	    gen_server:call(dist_ac, {distribution_changed, C}, infinity);
	{false, _, false} ->
	    error_logger:error_report("Distribution not changed: "
				      "Not allowed to add the 'distributed' "
				      "parameter."),
	    {error, {distribution_not_changed, "Not allowed to add the "
		     "'distributed' parameter"}};
	{false, false, _} ->
	    error_logger:error_report("Distribution not changed: "
				      "Not allowed to remove the "
				      "distribution parameter."),
	    {error, {distribution_not_changed, "Not allowed to remove the "
		     "'distributed' parameter"}}
    end.

%%-----------------------------------------------------------------
%% Check if distribution is changed in someway.
%%-----------------------------------------------------------------
is_dist_changed(Changed, New, Removed) ->
    C = case lists:keyfind(distributed, 1, Changed) of
	    false ->
		false;
	    {distributed, NewDistC} ->
		NewDistC
	end,
    N = case lists:keyfind(distributed, 1, New) of
	    false ->
		false;
	    {distributed, NewDistN} ->
		NewDistN
	end,
    R = lists:member(distributed, Removed),
    {C, N, R}.

%%-----------------------------------------------------------------
%% The change of the global_groups parameter is taken care of here
%%-----------------------------------------------------------------
do_global_groups_change(Changed, New, Removed) ->
    %% check if the global_groups parameter is changed.
    case is_gg_changed(Changed, New, Removed) of
	%%{changed, new, removed}
	{false, false, false} ->
	    ok;
	{C, false, false} ->
	    %% At last, update the parameter.
	    global_group:global_groups_changed(C);
	{false, N, false} ->
	    global_group:global_groups_added(N);
	{false, false, R} ->
	    global_group:global_groups_removed(R)
    end.

%%-----------------------------------------------------------------
%% Check if global_groups is changed in someway.
%%-----------------------------------------------------------------
is_gg_changed(Changed, New, Removed) ->
    C = case lists:keyfind(global_groups, 1, Changed) of
	    false ->
		false;
	    {global_groups, NewDistC} ->
		NewDistC
	end,
    N = case lists:keyfind(global_groups, 1, New) of
	    false ->
		false;
	    {global_groups, NewDistN} ->
		NewDistN
	end,
    R = lists:member(global_groups, Removed),
    {C, N, R}.
