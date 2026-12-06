%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_storage_data).
-moduledoc """
The data partition (docs/design-storage.md, "Interfaces"): its layout, which
the storage domain decides and no file system knows, and the supervisor that
serves it. The file system is erXos's F2FS, one `erx_fs` callback module,
`erx_f2fs`, and its volume process, `erx_f2fs_volume`, on the block service's
data window (docs/design-f2fs.md, "The layout and the mount").

**The layout.** The partition holds the trees the storage domain serves,
each a files service of its name (trees/0): `data`, the whole volume;
`packages`, the volume's `packages/` directory of installed app packages
(docs/design-packaging.md, "Where a package lies"), which holds `installed/`,
the packages whose checks passed, apart from any upload in progress; `home`,
the users' homes, `root/` and `home/NAME/` (docs/design-files.md, "A user's
home"); and the development state trees, `bt_state`, the volume's `bt/`, the
Bluetooth domain's store (docs/design-bluetooth.md, "Bonds and the store"),
`ssh_state`, its `ssh/`, the SSH domain's host key (docs/design-ssh.md,
"Host keys"), and `wifi_state`, its `wifi/`, the WiFi domain's development key
holder (docs/design-wifi.md, "Where the holder runs"); and `wifi_etc`, its `wifi_etc/`, the WiFi configuration
(docs/design-wifi.md, "The WiFi domain"), read-only to the WiFi domain and
read-write to the session templates that hold the `wifi` tree; each a directory
of its own, so the domains and templates the build grants it reach that
directory and no principal's files, nor another's. place/1 is the one table
of where each lies.

**A grant's arguments** (args/3) are the volume, the path of the grant's root
within it and the tree's subtree rules: a map from a facet row's `tree`
(abi/services/files.txt) to a function of the grantee that answers the path
the grant roots at, or `{error, einval}`. The file system's `subtree/3`
applies the map and roots a grant nowhere else; the rooted grant's arguments
carry no rules, so nothing roots within it. The rules: `installed` within
`packages`, the same root for every grantee, where the app template's grant
roots; `home` within `home`, the home of the grantee's user
(erx_ns:home_place/1), refused for a name that is not one path name, and made
when the volume lacks it, so a user's first login creates the home; and `apps`
within `data`, the app's own directory `apps/NAME/SIGNER/`
(docs/design-packaging.md, "Where an app's files lie"), NAME the grantee's
principal and SIGNER the signer its mint carries, refused unless both are
there and each is one path name, and made when the volume lacks it. The home
tree has no root of its own (root `none`, which the file system's init
refuses), so a home grant whose row states no tree is not started.

**The mount step** (mount/3, docs/design-storage.md, "The first boot") asks
the window whether its partition is fresh, its first boot's flag set over the
stamp the packer wrote. A fresh window is formatted (erx_f2fs:format/2), then
mounted, and only then is its flag cleared, so a cut before the clear leaves a
volume no client has written, which the next boot mounts since its block 0 is
no longer the stamp. Any other window is mounted and never formatted: blocks
that hold no volume, or a volume that fails its checks, fail the mount with
`eintegrity` and stay as they are. The one exception is the recovery option,
`erx.data=format` (docs/design-storage.md, "The recovery option"): a boot that
carries it formats the data window whose blocks the mount reader refuses,
{refused, eintegrity} (erx_f2fs_volume:start_link/2), after a warning line, and mounts the new volume, growing nothing and clearing no flag. Only this
module reads the option, once, in the holder's mount after its start (mounted/1), and the mount step applies it
to the data window alone. The volume mounts read-write, but read-only
on a trial boot, and on boot words erx_blk_table:boot/1 refuses (mode/1), whose
mount writes nothing: a trial meets a fresh
window only if the medium was written again after its update, and refuses it
with erofs before any write, so the trial is unhealthy and the committed slot
formats it (docs/design-storage.md, "Trial boots and concurrency"). After a read-write mount
the step makes each directory of made/0 the volume lacks, each after the one
it lies within; one it cannot make is logged and costs only the grants rooted
there, whose starts then fail at the file system's root/1, never the volume or
the `data` tree. A read-only mount makes nothing.

**The supervisor.** For each tree this domain's declaration names a files
service (erx_serves, docs/design-system.md, "The declaration"), the mint of
the files service of the tree's name, which hands other domains grants of
that tree alone (erx_fs_mint), and then the volume's holder, the data trees'
preparer (docs/design-startup.md, "The pending root"). A tree the declaration
does not name gets no mint, since the domain service refuses a ready report
that names more mints than the row declares services. No start waits on the
device (docs/design-recovery.md, "Restarts are paced"): each mint names
itself its service's mint and answers mint requests at once, with grants
whose root is pending, and the holder's start returns before it asks for the
data window. Only then does the holder mount the volume, register it as
erx_storage_volume, mount its `data` tree at `/data` in this domain, the
grant linked to it, and send each data mint, found among this supervisor's
children by its id, the tree's outcome: `{ok, Args}` over the volume, or
`none` when the block service answers that it has no data window or no
device, so the machine has no `/data`. Any other refusal of the window, a
device that did not answer within its deadline among them, and a mount that
fails end the holder after the domain's start, as a running child's failure. The strategy is one_for_all,
every child permanent and the restart intensity 0: when any ends, as the
holder does when its volume, its grant or its mount fails, this supervisor
ends, and through erx_storage_sup the storage domain, whose restart is paced
and mounts the volume afresh, so no later write races one the failed volume
left outstanding and every grant of the old incarnation ends with it.
""".

-behaviour(supervisor).

-include("generated/erx_abi.hrl").

-export([start_link/0, start_volume/1, start_mint/1]).
-export([mount/3, mode/1, trees/0, minted/1, args/3, make_layout/2]).
-export([init/1]).
%% The holder's process.
-export([volume_init/2]).
-export_type([recovery/0]).

%% Whether the boot carries the recovery option, erx.data=format: format, or none.
-type recovery() :: format | none.

%% The file system of the partition and the name its volume is registered as.
-define(FS, erx_f2fs).
-define(NAME, erx_storage_volume).
%% What the volume's mount may hold of its tables, a fixed share of the storage
%% domain's memory (docs/design-f2fs.md, "The mount's allowance"): the SIT of a
%% 32 GiB card, about 2.6 MiB, and the retired nids' masks, about 112 bytes for
%% each node the checkpoint counts and never more than for each NAT block of a copy,
%% with room for a chain erXos writes.
-define(ALLOWANCE, (8 bsl 20)).
%% The volume's metadata cache's shares, which the storage domain's memory holds
%% beyond its use at rest (abi/formats/f2fs.txt).
-define(SHARES, #{metadata => ?ERX_F2FS_CACHE_METADATA_BYTES, data => ?ERX_F2FS_CACHE_DATA_BYTES}).
-define(MIB_SECTORS, ((1 bsl 20) div ?ERX_VIRTIO_BLK_SECTOR_SIZE)).
-define(ROOT, <<"/">>).
-define(POINT, <<"/data">>).

-doc """
Starts the data trees' mints and then the volume's holder, their preparer, under
one_for_all, so they share one life; the volume mounts after the start.
""".
-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link(?MODULE, []).

-doc false.
init([]) ->
    Flags = #{strategy => one_for_all, intensity => 0, period => 1},
    Mints = [#{id => {mint, Tree}, start => {?MODULE, start_mint, [Tree]},
               restart => permanent, shutdown => brutal_kill, type => worker,
               modules => [erx_fs_mint]}
             || Tree <- minted(erx_serves:declared())],
    Volume = #{id => volume, start => {?MODULE, start_volume, [self()]},
               restart => permanent, shutdown => brutal_kill, type => worker,
               modules => [?MODULE, ?FS, erx_fs]},
    {ok, {Flags, Mints ++ [Volume]}}.

-doc """
Starts the volume's holder, linked to the caller, and returns before the holder
asks the block service for the data window. The holder, the data trees'
preparer (docs/design-startup.md, "The pending root"), then mounts the volume
and its `/data` in its own process, sends each data mint under Sup, found by its
id, the tree's outcome, and ends when the mount fails.
""".
-spec start_volume(pid()) -> {ok, pid()}.
start_volume(Sup) ->
    proc_lib:start_link(?MODULE, volume_init, [self(), Sup]).

-doc false.
-spec volume_init(pid(), pid()) -> no_return().
volume_init(Parent, Sup) ->
    proc_lib:init_ack(Parent, {ok, self()}),
    Volume = mounted(erx_blk_service:window(data)),
    _ = [erx_fs_mint:outcome(Mint, outcome(Volume, Tree))
         || {{mint, Tree}, Mint, _, _} <- supervisor:which_children(Sup), is_pid(Mint)],
    hold().

%% A data tree's outcome over the volume, or none on a machine without one.
outcome(none, _Tree) -> none;
outcome(Volume, Tree) -> {ok, args(?FS, Volume, Tree)}.

%% The volume on the block service's answer for the data window, registered and its
%% `data` tree mounted at /data, both linked to the holder; none when the service
%% answers that this boot has no data window: no disk, or a medium it refused for good
%% (erx_blk_service:window/1). A mount or a /data mount that fails, and an error of the
%% window, a device that did not answer within its deadline or a block service that is
%% gone among them, end the holder with {data_mount, Reason}, a running child's failure,
%% which the domain's paced restart retries, so a slow or silent device never makes
%% /data absent for a run.
mounted({ok, Window}) ->
    Volume = data_mount(mount(Window, mode(erx_device_record:records()), boot_option())),
    true = register(?NAME, Volume),
    ok = code:ensure_modules_loaded([erx_fs, erx_fs_grant, ?FS]),
    _Grant = data_mount(erx_fs:start_mounted(?FS, args(?FS, Volume, data), rw, ?POINT)),
    Volume;
mounted(none) ->
    none;
mounted({error, Reason}) ->
    exit({data_mount, Reason}).

data_mount({ok, Pid}) -> Pid;
data_mount({error, Reason}) -> exit({data_mount, Reason}).

%% The holder keeps the volume and the /data grant linked to it, and takes nothing.
hold() ->
    receive
        _ -> hold()
    end.

%% The recovery option as the domain library handed it to this domain, read here
%% alone (the chokepoint data-format-reader), so no other mount step has it.
boot_option() ->
    case erx_dist:data_format() of
        true -> format;
        false -> none
    end.

-doc """
Starts the mint of Tree's files service, which names itself the service's mint at once
and takes its outcome from the volume's holder (erx_fs_mint).
""".
-spec start_mint(atom()) -> {ok, pid()}.
start_mint(Tree) ->
    erx_fs_mint:start_link(Tree, ?FS:tree_name(), ?FS).

-doc """
The mount step on Window in Mode under Recovery: {ok, Volume}, the volume
process mounted on it, linked to the caller, or {error, Reason}, with no
volume left running: the window's eio, the format's refusal or eio, the
volume's errno, its mount reader's or its start's (eintegrity for blocks that
hold no volume or fail a check, enomem, enospc, eio, einval) or the clear's. A fresh window is formatted, mounted and then
cleared; any other is mounted alone, except that under Recovery `format`,
the recovery option, a read-write mount of a data window whose blocks the
mount reader refuses, {refused, eintegrity}, is followed by one warning line, a format and a mount, which clear
no flag; every other failure is answered as without it
(docs/design-storage.md, "The recovery option"). The holder's mount (mounted/1) reads the
option and hands it here, the one place that reads it.
""".
-spec mount(pid(), read_only | read_write, recovery()) -> {ok, pid()} | {error, term()}.
mount(Window, Mode, Recovery) ->
    try
        #{role := Role, fresh := Fresh, sectors := Sectors} = step(erx_blk_window:info(Window)),
        Volume = case {Fresh, Mode} of
                     {true, read_write} -> first_mount(Window, Sectors);
                     %% A trial writes nothing, so it formats nothing (design-storage's U4).
                     {true, read_only} -> refused(erofs);
                     {false, _} -> mount_or_recover(Window, Mode, Sectors, recovery(Role, Mode, Recovery))
                 end,
        logger:notice("storage: data partition mounted, f2fs, ~b MiB", [Sectors div ?MIB_SECTORS]),
        ok = case Mode of
                 read_write -> make_layout(?FS, Volume);
                 read_only -> ok
             end,
        {ok, Volume}
    catch
        throw:{?MODULE, Reason} -> {error, Reason}
    end.

%% A fresh window's first boot: formatted, mounted, and only then cleared.
first_mount(Window, Sectors) ->
    logger:notice("storage: data partition fresh; formatting f2fs, ~b MiB", [Sectors div ?MIB_SECTORS]),
    ok = formatted(Window),
    Volume = volume(started(Window, read_write)),
    ok = cleared(erx_blk_window:clear_fresh(Window), Volume),
    Volume.

%% A window that is not fresh, mounted. Under Recovery format a volume the
%% mount reader refuses, its verdict {refused, eintegrity} on blocks read
%% from the medium, is formatted after the warning line, which is logged
%% before the format's first write, and the new volume mounted. Every other
%% failure fails the mount as without the option, and the domain's paced
%% restart asks again: a read's, the allowance's, one unforeseen, and any
%% failure after the reader's verdict, eintegrity included, which comes from
%% work over state erXos's own writer may have changed, such as the orphans'
%% freeing or the mount checkpoint (docs/design-storage.md, "The recovery
%% option").
mount_or_recover(Window, Mode, Sectors, Recovery) ->
    case {started(Window, Mode), Recovery} of
        {{error, {refused, eintegrity}}, format} ->
            logger:warning("storage: data partition does not mount (eintegrity); erx.data=format: formatting it, "
                           "~b MiB, its files are lost", [Sectors div ?MIB_SECTORS]),
            ok = formatted(Window),
            volume(started(Window, Mode));
        {Started, _} ->
            volume(Started)
    end.

%% The recovery option reaches a read-write mount of the data window alone: a
%% trial writes nothing, and the vault, or any other window, is never formatted
%% by it.
recovery(data, read_write, format) -> format;
recovery(_Role, _Mode, _Recovery) -> none.

started(Window, Mode) ->
    erx_f2fs_volume:start_link(Window, #{allowance => ?ALLOWANCE, shares => ?SHARES, mode => Mode}).

%% The volume a start answered, or the mount step's failure, its errno
%% whether the mount reader refused the medium or the start failed after it.
volume({ok, Volume}) -> Volume;
volume({error, {refused, Errno}}) -> refused(Errno);
volume({error, Errno}) -> refused(Errno).

%% The format of Window, the whole of it, with a version, UUID and times of its
%% own, so every card's volume differs (docs/design-storage.md, "Formatting").
formatted(Window) ->
    Began = erlang:monotonic_time(millisecond),
    Options = #{start => ?ERX_MEDIUM_DATA_START, version => rand:uniform(1 bsl 30) * 2 - 1,
                uuid => rand:bytes(16), time => os:system_time(second)},
    ok = step(erx_f2fs:format(Window, Options)),
    logger:notice("storage: data partition formatted in ~.1f s",
                  [(erlang:monotonic_time(millisecond) - Began) / 1000]).

%% The flag cleared once the volume has mounted; a clear that fails ends the
%% volume, whose window stays fresh, so the domain's restart asks again.
cleared(ok, _Volume) ->
    ok;
cleared({error, Reason}, Volume) ->
    unlink(Volume),
    exit(Volume, kill),
    refused(Reason).

%% A step's answer, or the mount step's failure.
step(ok) -> ok;
step({ok, Value}) -> Value;
step({error, Reason}) -> refused(Reason).

%% The mount step's failure, Reason, which mount/3 answers.
-spec refused(term()) -> no_return().
refused(Reason) -> throw({?MODULE, Reason}).

-doc """
The mode the data volume mounts in on a boot of Records, the domain library's
`-erx_record` word lists (erx_device_record:records/0), as
erx_blk_table:boot/1 reads them: read_only on a trial boot, whose mount writes
nothing (docs/design-f2fs.md, F2-R5), and on boot words it refuses, which
cannot be told from a trial's; read_write on any other, `boot unknown none`
included, a boot with no slot selection (a netboot), which has no trial.
""".
-spec mode([[string()]]) -> read_only | read_write.
mode(Records) ->
    case erx_blk_table:boot(Records) of
        {ok, {trial, _Slot}} -> read_only;
        {ok, _NormalOrNone} -> read_write;
        {error, bad_boot} -> read_only
    end.

%% ---------------------------------------------------------------------------
%% The layout
%% ---------------------------------------------------------------------------

-doc "The trees of the partition, each served as the files service of its name.".
-spec trees() -> [atom()].
trees() -> [data, packages, home, bt_state, ssh_state, wifi_state, wifi_etc].

-doc "The trees of the partition Declaration (erx_serves:declared/0) names as files services.".
-spec minted(erx_serves:declaration()) -> [atom()].
minted(Declaration) ->
    [Tree || Tree <- trees(), lists:member({atom_to_binary(Tree), ?ERX_SERVICE_FILES}, Declaration)].

-doc """
The arguments of a grant of Tree over Volume, a volume of the file system
Module: the volume, the path of the tree's root, or `none` for the home tree,
and the tree's subtree rules.
""".
-spec args(module(), term(), atom()) -> {term(), binary() | none, erx_fs_grants:rules()}.
args(Module, Volume, Tree) -> {Volume, place(Tree), rules(Module, Volume, Tree)}.

%% Where each tree's root, and installed/, lies in the volume; the home tree has none.
place(data) -> ?ROOT;
place(packages) -> <<"/packages">>;
place(installed) -> <<"/packages/installed">>;
place(home) -> none;
place(bt_state) -> <<"/bt">>;
place(ssh_state) -> <<"/ssh">>;
place(wifi_state) -> <<"/wifi">>;
place(wifi_etc) -> <<"/wifi_etc">>.

%% Every directory the mount makes: each tree's root but the volume's, and installed/,
%% the one place a rule roots the same for every grantee.
made() -> [Path || Place <- trees() ++ [installed], Path <- [place(Place)], is_binary(Path), Path =/= ?ROOT].

rules(_Module, _Volume, packages) -> #{installed => fun(_Grantee) -> {ok, place(installed)} end};
rules(Module, Volume, home) -> #{home => fun(Grantee) -> home(Module, Volume, Grantee) end};
rules(Module, Volume, data) -> #{apps => fun(Grantee) -> app_data(Module, Volume, Grantee) end};
rules(_Module, _Volume, _Tree) -> #{}.

%% The home of Grantee's user, made when the volume lacks it.
home(Module, Volume, #{principal := User}) ->
    case erx_ns:home_place(User) of
        {ok, {Home, _Options}} ->
            ok = made_place(Module, Volume, Home),
            {ok, Home};
        {error, einval} = Refused ->
            Refused
    end;
home(_Module, _Volume, _Grantee) ->
    {error, einval}.

%% The app's own directory, apps/NAME/SIGNER, made when the volume lacks it.
app_data(Module, Volume, #{principal := Name, signer := Signer}) ->
    case one_name(Name) andalso one_name(Signer) of
        true ->
            Place = <<"/apps/", Name/binary, "/", Signer/binary>>,
            ok = made_place(Module, Volume, Place),
            {ok, Place};
        false ->
            {error, einval}
    end;
app_data(_Module, _Volume, _Grantee) ->
    {error, einval}.

%% Whether Name is one path name: not empty, . or .., and holding no / or NUL.
one_name(Name) ->
    is_binary(Name) andalso Name =/= <<>> andalso Name =/= <<".">> andalso Name =/= <<"..">>
        andalso binary:match(Name, [<<"/">>, <<0>>]) =:= nomatch.

%% A grant's root the volume lacks, made.
made_place(Module, Volume, Place) -> made(make_path(Module, Volume, Place), Place).

-doc """
The mount step's directories: each of made/0 that Volume, a read-write volume
of Module, lacks. One that cannot be made is logged, and its grants fail
their starts.
""".
-spec make_layout(module(), term()) -> ok.
make_layout(Module, Volume) ->
    lists:foreach(fun(Path) -> ok = made(make_path(Module, Volume, Path), Path) end, made()).

%% A directory that cannot be made is logged; its grants then fail their starts at root/1.
made(ok, _Path) ->
    ok;
made({error, Reason}, Path) ->
    _ = erx_log:debug(io_lib:format("erx_storage_data: cannot make ~s: ~p; its grants fail their starts",
                                    [Path, Reason])),
    ok.

%% Each directory on Path that the volume lacks, made through Module's own
%% callbacks on a grant of the whole volume, whose every walk and make the
%% calling process forgets before it answers. The callers, the volume's holder and a
%% grant rooting a home or an app's directory before its tree starts, hold no node of the volume, so the
%% forgets drop no hold of theirs.
make_path(Module, Volume, Path) ->
    {ok, Fs} = Module:init({Volume, ?ROOT, #{}}),
    case Module:root(Fs) of
        {ok, _Tree, Top, _Qid} -> make_under(Module, Fs, Top, binary:split(Path, <<"/">>, [global, trim_all]), []);
        {error, _} = Error -> Error
    end.

make_under(Module, Fs, _Dir, [], Held) ->
    forget(Module, Fs, Held);
make_under(Module, Fs, Dir, [Name | Rest], Held) ->
    Reply = case Module:walk(Dir, Name, Fs) of
                {error, enoent} -> Module:make(Dir, Name, {directory, 8#755, self()}, Fs);
                Walked -> Walked
            end,
    case Reply of
        {ok, Node, _Qid} ->
            make_under(Module, Fs, Node, Rest, [Node | Held]);
        {error, _} = Error ->
            ok = forget(Module, Fs, Held),
            Error
    end.

%% The holds a walk or make placed for this process, for a module that keeps them.
forget(Module, Fs, Held) ->
    case erlang:function_exported(Module, forget, 2) of
        true -> lists:foreach(fun(Node) -> Module:forget(Node, Fs) end, Held);
        false -> ok
    end.
