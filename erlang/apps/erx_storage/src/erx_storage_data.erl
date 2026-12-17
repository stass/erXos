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
module reads the option, once, in the mount's process after its start (mounted/2), and the mount step applies it
to the data window alone. The volume mounts read-write, but read-only
on a trial boot, and on boot words erx_blk_table:boot/1 refuses (mode/1), whose
mount writes nothing: a trial meets a fresh
window only if the medium was written again after its update, and refuses it
with erofs before any write, so the trial is unhealthy and the committed slot
formats it (docs/design-storage.md, "Trial boots and concurrency"). After a read-write mount
the step makes each directory of made/0 the volume lacks, each after the one
it lies within; one it cannot make is logged and costs only the grants rooted
there, whose starts then fail at the file system's root/1, never the volume or
the `data` tree. A read-only mount makes nothing. A home's or an app's directory a grant
roots at is made, when the volume lacks it, by the file system's root/1 as
the grant starts (rules/1, `{make, Path}`).

**The supervisor** (docs/design-startup.md, "The pending root";
docs/design-f2fs.md, "The layout and the mount") starts, in this order, none of
them waiting on the device (docs/design-recovery.md, "Restarts are paced"): the
volume (erx_f2fs_volume:start/0), pending, registered as erx_storage_volume, the
owner of every data tree's grants, which takes grants as rows and holds their
records until it has its state; the mount, in a process of its own, whose start
returns before it asks the block service for the data window; and, for each tree
this domain's declaration names a files service (erx_serves, docs/design-system.md,
"The declaration"), the mint of the files service of the tree's name, which hands
other domains grants of that tree alone, each a row it adds to the volume rooted at
the tree's place (erx_fs_mint:start_rows/3). A tree the declaration does not name
gets no mint, since the domain service refuses a ready report that names more mints
than the row declares services. The mount then mounts the volume in its own process
(mount/3), hands the volume its state (erx_f2fs_volume:hand/2), which roots every
row and answers the records it held, adds the volume's own grant of the `data` tree
and mounts it at `/data` in this domain, and ends. When the declaration names the
durability service `data_durability`, the supervisor also starts its mint
(start_durability/0), whose facet the system domain's ordered end asks for the volume's
freezing checkpoint (docs/design-system.md, "Shutting down", step 2), so a write the
volume answered before a reboot is on the medium however recent it is. When the block service answers
that it has no data window or no device, the machine has no `/data`: the mount
hands the volume the outcome `none`, at which the volume ends, and every grant with
it. Any other refusal of the window, a device that did not answer within its
deadline among them, and a mount that fails end the mount after the domain's start,
as a running child's failure. The strategy is one_for_all, the mints permanent, the
volume and the mount transient, as each ends by design at the outcome none and after
its handover, and the restart intensity 0: when any ends abnormally, as the volume
does when a write or its window fails, this supervisor ends, and through
erx_storage_sup the storage domain, whose restart is paced and mounts the volume
afresh, so no later write races one the failed volume left outstanding and every
grant of the old incarnation ends with it.
""".

-behaviour(supervisor).

-include("generated/erx_abi.hrl").

-export([start_link/0, start_volume/0, start_mount/0, start_mint/1, start_durability/0, freeze/1]).
-export([mount/3, mode/1, trees/0, minted/1, args/1, make_layout/2, allowance/0]).
-export([init/1]).
%% The mount's process.
-export([mount_init/1]).
-export_type([recovery/0]).

%% Whether the boot carries the recovery option, erx.data=format: format, or none.
-type recovery() :: format | none.

%% The file system of the partition and the name its volume is registered as.
-define(FS, erx_f2fs).
-define(NAME, erx_storage_volume).
%% The volume's metadata cache's shares, which the storage domain's memory holds
%% beyond its use at rest (abi/formats/f2fs.txt).
-define(SHARES, #{metadata => ?ERX_F2FS_CACHE_METADATA_BYTES, data => ?ERX_F2FS_CACHE_DATA_BYTES,
                  dirty => ?ERX_F2FS_DIRTY_BYTES}).
-define(MIB_SECTORS, ((1 bsl 20) div ?ERX_VIRTIO_BLK_SECTOR_SIZE)).
-define(ROOT, <<"/">>).
-define(POINT, <<"/data">>).

-doc """
Starts the data volume pending, then the data trees' mints, each holding the volume's
pid, and then its mount, under one_for_all, so they share one life; the volume mounts
after the start. The mints start before the mount, which may end the volume at once
on a machine without a data window.
""".
-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link(?MODULE, []).

-doc false.
init([]) ->
    Flags = #{strategy => one_for_all, intensity => 0, period => 1},
    %% The volume ends with no tree on a machine without a data window, and the mount
    %% once it has handed the volume its outcome; neither end ends the others.
    Volume = #{id => volume, start => {?MODULE, start_volume, []},
               restart => transient, shutdown => brutal_kill, type => worker,
               modules => [erx_f2fs_volume, ?FS, erx_fs]},
    Mount = #{id => mount, start => {?MODULE, start_mount, []},
              restart => transient, shutdown => brutal_kill, type => worker, modules => [?MODULE]},
    Mints = [#{id => {mint, Tree}, start => {?MODULE, start_mint, [Tree]},
               restart => permanent, shutdown => brutal_kill, type => worker,
               modules => [erx_fs_mint]}
             || Tree <- minted(erx_serves:declared())],
    %% The durability service's name is written out, here and in start_durability/0,
    %% so the facet-name check (tools/lib/erx/facet_names.rb) holds it to the manifest.
    Durability = [#{id => durability, start => {?MODULE, start_durability, []},
                    restart => permanent, shutdown => brutal_kill, type => worker,
                    modules => [erx_durability]}
                  || lists:member({<<"data_durability">>, ?ERX_SERVICE_DURABILITY}, erx_serves:declared())],
    {ok, {Flags, [Volume | Mints] ++ Durability ++ [Mount]}}.

-doc """
Starts the data volume, linked to the caller, pending: the owner of every data tree's
grants, registered as erx_storage_volume, which takes grants as rows at once and holds
their records until the mount hands it the mounted volume (erx_f2fs_volume:start/0).
""".
-spec start_volume() -> {ok, pid()}.
start_volume() ->
    {ok, Volume} = erx_f2fs_volume:start(),
    true = register(?NAME, Volume),
    {ok, Volume}.

-doc """
Starts the volume's mount, linked to the caller, and returns before it asks the block
service for the data window. The mount then mounts the volume in its own process,
hands the volume its outcome, adds the volume's own grant of the `data` tree and mounts
it at `/data` in this domain, and ends; a mount that fails ends it with the failure.
""".
-spec start_mount() -> {ok, pid()}.
start_mount() ->
    proc_lib:start_link(?MODULE, mount_init, [self()]).

-doc false.
-spec mount_init(pid()) -> ok.
mount_init(Parent) ->
    proc_lib:init_ack(Parent, {ok, self()}),
    mounted(whereis(?NAME), erx_blk_service:window(data)).

%% The volume's outcome on the block service's answer for the data window: the mounted
%% volume, with its `data` tree mounted at /data by a grant of the volume's own domain;
%% none when the service answers that this boot has no data window: no disk, or a medium
%% it refused for good (erx_blk_service:window/1), at which the volume ends and the
%% machine has no /data. A mount or a /data mount that fails, and an error of the
%% window, a device that did not answer within its deadline or a block service that is
%% gone among them, end the mount with {data_mount, Reason}, a running child's failure,
%% which the domain's paced restart retries, so a slow or silent device never makes
%% /data absent for a run.
mounted(Volume, {ok, Window}) ->
    {ok, State} = data_mount(mount(Window, mode(erx_device_record:records()), boot_option())),
    ok = erx_f2fs_volume:hand(Volume, State),
    {ok, Handle} = data_mount(erx_fs:grant(Volume, rw, #{args => args(data)})),
    _ = erx_ns:unmount(?POINT),
    ok = data_mount(erx_ns:mount(Handle, ?POINT, [rw]));
mounted(Volume, none) ->
    erx_fs:outcome(Volume, none);
mounted(_Volume, {error, Reason}) ->
    exit({data_mount, Reason}).

data_mount(ok) -> ok;
data_mount({ok, _} = Done) -> Done;
data_mount({error, Reason}) -> exit({data_mount, Reason}).

%% The recovery option as the domain library handed it to this domain, read here
%% alone (the chokepoint data-format-reader), so no other mount step has it.
boot_option() ->
    case erx_dist:data_format() of
        true -> format;
        false -> none
    end.

-doc """
Starts the mint of Tree's files service, which names itself the service's mint at once
and adds each grant it makes as a row of the volume, rooted at Tree's place (erx_fs_mint).
""".
-spec start_mint(atom()) -> {ok, pid()}.
start_mint(Tree) ->
    erx_fs_mint:start_rows(Tree, whereis(?NAME), args(Tree)).

-doc """
Starts the mint of the data volume's durability facet, `data_durability`, through which
the system domain's ordered end freezes the volume (erx_durability; docs/design-storage.md,
"Interfaces"): its freeze is freeze/1 of the volume this supervisor started.
""".
-spec start_durability() -> {ok, pid()}.
start_durability() ->
    Volume = whereis(?NAME),
    erx_durability:start_link(data_durability, fun() -> freeze(Volume) end).

-doc """
The freeze of Volume (docs/design-f2fs.md, "Freezing"). On a boot with no data window,
which only the block service's verdict decides (erx_blk_service:window/1 answering
`none`, once per boot), `ok` at once: the volume ended at its outcome `none` having
acknowledged no write. Otherwise its freezing checkpoint: `ok` once an unmount
checkpoint holds every write the volume answered and the window's flush is answered,
after which the volume answers every mutation erofs; `{error, eio}` when a write or the
flush failed, the volume ending, or when the volume has already ended, since writes it
acknowledged may then not be on the medium.
""".
-spec freeze(pid()) -> ok | {error, eio}.
freeze(Volume) ->
    case erx_blk_service:window(data) of
        none -> ok;
        _ -> erx_f2fs_volume:checkpoint(Volume, #{freeze => true})
    end.

-doc """
The mount step on Window in Mode under Recovery, in the calling process:
{ok, State}, the volume mounted on it (erx_f2fs_volume:mount/2), its layout
made, or {error, Reason}: the window's eio, the format's refusal or eio, the
volume's errno, its mount reader's or its start's (eintegrity for blocks that
hold no volume or fail a check, enomem, enospc, eio, einval) or the clear's. A fresh window is formatted, mounted and then
cleared; any other is mounted alone, except that under Recovery `format`,
the recovery option, a read-write mount of a data window whose blocks the
mount reader refuses, {refused, eintegrity}, is followed by one warning line, a format and a mount, which clear
no flag; every other failure is answered as without it
(docs/design-storage.md, "The recovery option"). The mount's process (mounted/2) reads the
option and hands it here, the one place that reads it.
""".
-spec mount(pid(), read_only | read_write, recovery()) -> {ok, map()} | {error, term()}.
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
        {ok, case Mode of
                 read_write -> make_layout(?FS, Volume);
                 read_only -> Volume
             end}
    catch
        throw:{?MODULE, Reason} -> {error, Reason}
    end.

%% A fresh window's first boot: formatted, mounted, and only then cleared.
first_mount(Window, Sectors) ->
    logger:notice("storage: data partition fresh; formatting f2fs, ~b MiB", [Sectors div ?MIB_SECTORS]),
    ok = formatted(Window),
    Volume = volume(started(Window, read_write)),
    ok = cleared(erx_blk_window:clear_fresh(Window)),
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
    erx_f2fs_volume:mount(Window, #{allowance => allowance(), shares => ?SHARES, mode => Mode}).

%% The volume a start answered, or the mount step's failure, its errno
%% whether the mount reader refused the medium or the start failed after it.
volume({ok, Volume}) -> Volume;
volume({error, {refused, Errno}}) -> refused(Errno);
volume({error, Errno}) -> refused(Errno).

%% The format of Window, the whole of it, with a version, UUID and times of its
%% own, so every card's volume differs (docs/design-storage.md, "Formatting").
%% A partition whose volume the mount's allowance would refuse is refused
%% before the format's first write, with an error line naming its size and
%% the largest the allowance admits, and the mount step fails, as a mount
%% that fails does.
formatted(Window) ->
    Began = erlang:monotonic_time(millisecond),
    Options = #{start => ?ERX_MEDIUM_DATA_START, allowance => allowance(), version => rand:uniform(1 bsl 30) * 2 - 1,
                uuid => rand:bytes(16), time => os:system_time(second)},
    case erx_f2fs:format(Window, Options) of
        ok ->
            logger:notice("storage: data partition formatted in ~.1f s",
                          [(erlang:monotonic_time(millisecond) - Began) / 1000]);
        {error, {allowance, #{sectors := Sectors, largest := Largest}} = Reason} ->
            logger:error("storage: data partition of ~b MiB is larger than /data supports, ~b MiB at most; "
                         "not formatted, nothing written", [Sectors div ?MIB_SECTORS, Largest div ?MIB_SECTORS]),
            refused(Reason);
        {error, Reason} ->
            refused(Reason)
    end.

-doc """
What the volume's mount may hold, in bytes, a fixed share of the storage
domain's memory (docs/design-f2fs.md, "The mount's allowance"): the most a
mount holds of the volume on the largest data partition erXos formats,
abi/medium.txt's medium_data_sectors_max, whatever the volume holds and
wherever a cut fell (erx_f2fs_format:worst/1), so the format admits every
partition up to that one and every volume it writes mounts. The storage
domain's memory row holds it (config/manifest/development.txt).
""".
-spec allowance() -> pos_integer().
allowance() -> erx_f2fs_format:worst(#{start => ?ERX_MEDIUM_DATA_START, sectors => ?ERX_MEDIUM_DATA_SECTORS_MAX}).

%% The flag cleared once the volume has mounted; a clear that fails ends the
%% volume, whose window stays fresh, so the domain's restart asks again.
cleared(ok) ->
    ok;
cleared({error, Reason}) ->
    refused(Reason).

%% A step's answer, or the mount step's failure.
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
The arguments of a grant of Tree: the path of the tree's root in the volume, or
`none` for the home tree, and the tree's subtree rules.
""".
-spec args(atom()) -> {binary() | none, erx_fs_grants:rules()}.
args(Tree) -> {place(Tree), rules(Tree)}.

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

rules(packages) -> #{installed => fun(_Grantee) -> {ok, place(installed)} end};
rules(home) -> #{home => fun home/1};
rules(data) -> #{apps => fun app_data/1};
rules(_Tree) -> #{}.

%% The home of Grantee's user, made when the volume lacks it (erx_f2fs:root/1).
home(#{principal := User}) ->
    case erx_ns:home_place(User) of
        {ok, {Home, _Options}} -> {ok, {make, Home}};
        {error, einval} = Refused -> Refused
    end;
home(_Grantee) ->
    {error, einval}.

%% The app's own directory, apps/NAME/SIGNER, made when the volume lacks it.
app_data(#{principal := Name, signer := Signer}) ->
    case one_name(Name) andalso one_name(Signer) of
        true -> {ok, {make, <<"/apps/", Name/binary, "/", Signer/binary>>}};
        false -> {error, einval}
    end;
app_data(_Grantee) ->
    {error, einval}.

%% Whether Name is one path name: not empty, . or .., and holding no / or NUL.
one_name(Name) ->
    is_binary(Name) andalso Name =/= <<>> andalso Name =/= <<".">> andalso Name =/= <<"..">>
        andalso binary:match(Name, [<<"/">>, <<0>>]) =:= nomatch.

-doc """
The mount step's directories: each of made/0 that Volume, the state of a
read-write volume of Module, a shared tree, lacks, made through Module's own
callbacks on a grant of the volume's root that is made where it lacks it, whose
holds are forgotten before this answers: the volume after them. One that cannot
be made is logged, and its grants fail their starts.
""".
-spec make_layout(module(), term()) -> term().
make_layout(Module, Volume) ->
    lists:foldl(fun(Path, V) -> made(made_path(Module, V, Path), Path) end, Volume, made()).

made_path(Module, Volume, Path) ->
    {shared, Grant} = Module:init({{make, Path}, #{}}),
    case Module:root({Grant, Volume}) of
        {{ok, _Tree, Node, _Qid}, Volume1} ->
            {ok, Volume2} = Module:forget(Node, {Grant, Volume1}),
            {ok, Volume2};
        {{error, _} = Error, Volume1} ->
            {Error, Volume1}
    end.

%% A directory that cannot be made is logged; its grants then fail their starts at root/1.
made({ok, Volume}, _Path) ->
    Volume;
made({{error, Reason}, Volume}, Path) ->
    _ = erx_log:debug(io_lib:format("erx_storage_data: cannot make ~s: ~p; its grants fail their starts",
                                    [Path, Reason])),
    Volume.
