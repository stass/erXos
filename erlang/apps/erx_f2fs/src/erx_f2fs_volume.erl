%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_volume).
-moduledoc """
The volume of a mounted F2FS volume (docs/design-f2fs.md, "One process
owns a volume" and "Processes and ownership"): its state, and the volume
process that holds it, reads and writes its window and is the one client
of that window. The volume process is its tree's owner, an erx_fs owner of
the shared tree erx_f2fs serves (start/0): each erx_fs callback of a grant
is one step of this module on the state the owner keeps (step/3,
release/4), so a record's walk and operation run in the process that
holds the state, with no other process between and no call to make.

The volume starts pending (start/0), before anything waits on the device,
and takes grants as rows at once; mount/2 mounts a window in the process
that calls it, the mount process, the window's only client until it hands
the mounted state to the volume as its tree's outcome (erx_fs:outcome/2),
which adopt/1 takes up in the volume: from then on the volume is the
window's only client. A mount that fails hands nothing; its process ends.
start_link/2 does both in the caller, for the volume's own tests. Requests
run one at a time, in the order they arrive, so no two interleave. What a
request does is erx_f2fs_request's, pure; this module does its effects.
A step reads the volume's metadata cache, erx_blk_cache, of the kinds
erx_f2fs_core:kinds/1 names. One that answers {need, Needs} has those
blocks read, every contiguous run of them as one window request of at
most the window's max_sectors, all sent at once and collected in order,
each admitted as the kind it was needed as, and runs again from the
start. The cache trims to the shares mount/2 was given only after a step
answers and after each written batch, so every block a step was given
stays until it answers. A write the window answered ok replaces the
entry at each of its blocks, as the kind erx_f2fs_core:written_kind/3
names, and a run it refused leaves no entry, so no entry disagrees with
the medium. The mount's own blocks, the SIT among them, are read into a
map of the mount's own and never cached: the mount's state holds what it
decoded; the cache is made once the superblock is known, for the root's
read and every step after it.

A step that fails a check of the medium answers eintegrity (errno/1)
and a block read the window refuses answers eio, each logging one line
naming the node and the rule, or the blocks; the volume goes on.

A volume started with mode read_write mounts read-write when its window's
role is writable and the mount answers read_write, and read-only
otherwise, with a log line naming why. A read-write mount builds
erx_f2fs_core's state and writes the mount checkpoint before it serves
anything ("Read-write mounts: the mount checkpoint"). A read-only mount of
a volume holding a chain builds that state too, replays the chain in it
and serves its read-only view, writing nothing ("Read-only mounts"). A
read-write volume's requests read the state's view, and every change is held in the state until an fsync,
checkpoint/2, unmount/1 or the checkpoint timer runs erx_f2fs_plan's
checkpoint, an unmount checkpoint for a freeze or an unmount and an
ordinary one otherwise: each
phase's blocks written, contiguous ones as one request, all sent at
once, then a flush, and the committed state adopted only once the last
flush is answered
("Checkpoints"). A write writes nothing: its blocks are made dirty in a
state of its own ("Dirty file blocks"), and a drain, the first phase of
a checkpoint or of an fsync's record, gives them addresses and writes
them before that plan's first flush, its state adopted only once they
are written (ordering 1); a state the room rule refuses is dropped while the volume cleans or
checkpoints, and the step is tried again, and a write past the space the
volume offers answers enospc having changed nothing. Every block written
replaces the cache's entry at its address, so no read and no plan takes a
block older than the medium's. A write or flush the window refuses ends the
volume with eio: until the last flush, the medium holds the committed
checkpoint whole, and the restart mounts it. A freeze leaves a read-only
volume behind its unmount checkpoint ("Freezing"): it reads the committed
state, answers every mutation erofs, keeps no holds and runs no timer, so
nothing it does writes again; its orphans are listed in that checkpoint,
for the next mount to free.

A read-write volume runs the checkpoint timer of "What is durable when":
a tick every period from its mount, f2fs_checkpoint_period_ms unless
start_link is given another, on which the volume checkpoints what the
epoch holds, if anything: between two requests, or, when the tick falls
due while a request runs, before that request's next step. So a change
no fsync commits is durable within about one period of being made,
whichever request, release or step made it and however long a request
runs, and a volume with nothing to commit writes nothing. A checkpoint
commits a prefix of the volume's steps, a write's blocks with it, so a
rename over an existing name is durable only with the data its file was
given before it.

A read-write volume runs erx_f2fs_clean's steps ("The cleaner"). After
each request, while the cleaner is due, it asks itself for one cleaning
step, which runs after the requests already waiting, so requests run
between steps. A step the room rule refuses waits for rounds of
foreground cleaning, each a cleaning step while the cleaner is due, else
a checkpoint of what the epoch holds, and answers enospc when a round
can make no room or a bound of rounds has passed. A cleaning step's moves
are written before the state holding them is adopted, as a drain's are,
and only a state the rule admits for cleaning is; the checkpoint the
cleaner asks for is taken. A step over a victim that fails a check is
logged, and the state passing that section over is adopted, so no later
step takes it again until the section is free or the volume is mounted
again; a block read the window refuses ends the step, which the next
request asks for again.

A read-write volume keeps the holds of "The interface" beside its core
state, never in it, so a request that changes only holds leaves that
state, and the cleaner's verdict kept over it, as they were:
a walk's or a make's answer holds the node for its holder, the grant the
step runs for, until that grant's forget, and each handle an open, a hold
or a file make answers, numbered from the volume's one count, which rises
for its life, holds its file until the clunk of that handle, so a repeated
clunk, or a clunk through another grant, releases no other open's hold. A
grant's owner forgets what it walked and clunks what it opened when the
grant ends. A request made through call/2, the volume's own tests' way in,
holds for the calling process, whose end, seen by a monitor, releases all
its walks and handles held. An inode that loses its last name stays an orphan
while anything holds it, so its handles go on reading it. After every
request, release and end, each orphan no grant holds is freed by reap
steps, each stored as a change is, so a checkpoint may fall between
them and list the orphan; one whose freeing fails a check stays an
orphan, logged, for the next mount. The mount frees every orphan its
checkpoint lists before the mount checkpoint, and refuses the volume
when one fails ("Orphan cleanup"): eintegrity when its blocks failed a
check, eio when a block read failed. A move of several moves,
{and_then, First, Next}, runs First and, unless it answered an error,
Next; {steps, Change, Next} makes Change while it answers more, each
step stored, then runs Next.

The volume keeps its files' versions ("Nodes and identity"): one value
drawn from the domain's counter at the mount, which every file it has not
changed takes, and a value drawn when a step is adopted for each file
whose data, size or entries erx_f2fs_core answers the step changed, which
the file keeps until its reap; a step that would keep more than
f2fs_versions_max files' values makes its value the one every file takes
and keeps none apart. A request reads them through its reader
(erx_f2fs_request:reader/2). A
counter that can draw no more fails the mount, or refuses the step, eio.
""".
-export([start/0, mount/2, hand/2, start_link/2, call/2, checkpoint/2, unmount/1]).
%% The steps of the volume's owner, for erx_f2fs's callbacks.
-export([adopt/1, step/3, release/4, info/2]).

-ifdef(TEST).
-export([read_only_from/2, errno/1, write_runs/2]).
-endif.

-include("generated/erx_abi.hrl").

-define(BLOCK_SIZE, (1 bsl ?ERX_F2FS_LOG_BLOCK_SIZE)).
%% The window's sector.
-define(SECTOR_SIZE, 512).
-define(SECTORS_PER_BLOCK, (?BLOCK_SIZE div ?SECTOR_SIZE)).
-define(MIB_SECTORS, ((1 bsl 20) div ?SECTOR_SIZE)).
-doc """
Starts the volume, linked to the caller, pending: its tree's owner, which
takes grants as rows and holds their records until the mount hands it the
mounted state (mount/2, erx_fs:outcome/2), or ends at an outcome of none.
""".
-spec start() -> {ok, pid()}.
start() ->
    erx_fs:start_owner(erx_f2fs, {pending, erx_f2fs:tree_name()}, #{shared => true}).

-doc """
The volume over Window, mounted in the caller (mount/2) and handed to a
volume start/0 starts, linked to the caller: {ok, Pid}, or the mount's
failure, with no volume left.
""".
-spec start_link(pid(), #{allowance := non_neg_integer(), shares := shares(),
                          mode => read_only | read_write, period => pos_integer()}) ->
          {ok, pid()} | {error, {refused, atom()} | atom()}.
start_link(Window, #{allowance := _} = Options) when is_pid(Window) ->
    {ok, Volume} = start(),
    case mount(Window, Options) of
        {ok, State} ->
            ok = hand(Volume, State),
            {ok, Volume};
        {error, _} = Failed ->
            unlink(Volume),
            exit(Volume, kill),
            Failed
    end.

-doc """
The storage domain's shares of a volume in bytes: the metadata cache's two
(erx_blk_cache:shares/0) and the dirty state's.
""".
-type shares() :: #{metadata := non_neg_integer(), data := non_neg_integer(), dirty := non_neg_integer()}.

-doc """
The state of the volume over Window, an erx_blk_window, mounted in the
calling process with at most Allowance bytes of tables: {ok, State}; {error, {refused,
Errno}} when the mount reader, erx_f2fs_mount:mount/3, which reads only the
medium, refuses what it holds: eintegrity for read blocks that fail a check
or a chain the mount reader cannot keep, enomem for tables that pass the allowance, eio for a
window shorter than the volume its superblocks describe; or {error, Errno}
for a failure of the volume's start outside that verdict: eintegrity for
orphans whose freeing or a mount checkpoint whose plan fails a check, enospc
for a mount checkpoint that finds no room, eio for a block read, write or
flush that failed, a window whose info fails, a file version counter that is
exhausted, a mount checkpoint that spent the mount's life (lived/2) or a
rule of erXos's own writer that a step broke, and einval for
a window whose requests cannot carry a block. Only {refused, eintegrity}
says that the medium holds no volume erXos can read; a later eintegrity
comes from work over state erXos's own writer may have changed. Mode,
read_only unless given, asks for a read-write mount; period, in
milliseconds, is its checkpoint timer's, f2fs_checkpoint_period_ms unless
given. Shares are the metadata cache's two shares in bytes, of metadata
blocks and their forms and of files' data blocks (docs/design-storage.md,
"The metadata cache"), a data share of 0 keeping a data block for its
step alone, and the dirty state's share in bytes, which the room rule
holds a read-write volume's steps to (docs/design-f2fs.md, "The volume
state").
""".
-spec mount(pid(), #{allowance := non_neg_integer(), shares := shares(),
                     mode => read_only | read_write, period => pos_integer()}) ->
          {ok, map()} | {error, {refused, atom()} | atom()}.
mount(Window, #{allowance := Allowance, shares := #{metadata := _, data := _, dirty := _} = Shares} = Options)
  when is_pid(Window) ->
    mounted({Window, Allowance, Shares, maps:get(mode, Options, read_only),
             maps:get(period, Options, ?ERX_F2FS_CHECKPOINT_PERIOD_MS)}).

-doc """
Checkpoints Volume, the durability facet's call (docs/design-f2fs.md, "The
interface"): ok once the checkpoint's last flush is answered, or eio, the
volume ending, when a write or flush failed. Without a freeze a read-write
volume writes an ordinary checkpoint of what its epoch changed, if
anything. With one it writes an unmount checkpoint, whether or not the
epoch changed anything, and is frozen from its commit: it answers every
mutation erofs, as a read-only volume does, and writes nothing more
("Freezing"). A read-only or frozen volume answers ok at once.
""".
-spec checkpoint(pid(), #{freeze := boolean()}) -> ok | {error, eio}.
checkpoint(Volume, #{freeze := Freeze}) when is_boolean(Freeze) -> call(Volume, {checkpoint, Freeze}).

-doc """
Unmounts Volume: a read-write volume first writes an unmount checkpoint,
as a freeze does. ok, or eio when that checkpoint failed; the volume ends
either way.
""".
-spec unmount(pid()) -> ok | {error, eio}.
unmount(Volume) -> call(Volume, unmount).

-doc """
Hands Volume, a volume start/0 started, State, which mount/2 answered in the calling
process: its outcome, after the cache's tables pass to it, so the calling process
holds nothing of the volume from then on.
""".
-spec hand(pid(), map()) -> ok.
hand(Volume, #{cache := Cache} = State) ->
    ok = erx_blk_cache:give_away(Cache, Volume),
    erx_fs:outcome(Volume, {ok, State}).

-doc """
Request, checkpoint or unmount on Volume, eio once the volume has ended: a
message of the volume's own domain, which only its tests and its checkpoint
and unmount send; a request's holds are the calling process's.
""".
-spec call(pid(), erx_f2fs_request:request() | {checkpoint, boolean()} | unmount) -> term().
call(Volume, Request) ->
    Alias = monitor(process, Volume, [{alias, reply_demonitor}]),
    Volume ! {?MODULE, Alias, self(), Request},
    receive
        {Alias, Reply} -> Reply;
        {'DOWN', Alias, process, _, _} -> {error, eio}
    end.

%%% The mount

%% The mount, in the calling process; the timer and the window's watch are
%% the volume's (adopt/1).
mounted({Window, Allowance, Shares, Mode, Period}) ->
    case erx_blk_window:info(Window) of
        {ok, #{sectors := Sectors, max_sectors := MaxSectors, role := Role}}
          when is_integer(MaxSectors), MaxSectors >= ?SECTORS_PER_BLOCK ->
            Effects = #{window => Window, max_blocks => MaxSectors div ?SECTORS_PER_BLOCK,
            dirty_share => maps:get(dirty, Shares),
                        monitors => #{}, stuck => #{}, period => Period, handles => 1},
            Partition = Sectors div ?SECTORS_PER_BLOCK,
            Mount = fun(Blocks) -> erx_f2fs_mount:mount(Partition, Allowance, Blocks) end,
            case rooted(Mount, Shares, Effects) of
                {{ok, Volume}, Cached} ->
                    case mount_versions() of
                        {ok, Versions} ->
                            mounted_state(Cached#{volume => Volume, versions => Versions},
                                             writable(Mode, Role, Volume), Allowance);
                        {error, eio} ->
                            {error, eio}
                    end;
                {{error, {allowance, {tables, Bytes}} = Failure}, _Effects} ->
                    %% The admission the format asks too
                    %% (erx_f2fs_mount:admit_tables/4) refused the tables: named
                    %% with the partition's size and the largest partition whose
                    %% fresh volume the allowance admits, from a start on a 2 MiB
                    %% boundary, as every partition of abi/medium.txt starts.
                    logger:error("f2fs: a volume of ~b MiB needs ~b bytes for its tables, past the mount's allowance of "
                                 "~b bytes; this mount takes partitions of at most ~b MiB as erXos formats them",
                                 [Sectors div ?MIB_SECTORS, Bytes, Allowance, erx_f2fs_format:largest(0, Allowance) div ?MIB_SECTORS]),
                    {error, {refused, errno(Failure)}};
                {{error, _Failure} = Refused, _Effects} ->
                    %% The mount reader's verdict, the one shape a start
                    %% answers for it (start_link/2).
                    {error, {refused, refused(Refused)}};
                {{unread, _Runs} = Unread, _Effects} ->
                    {error, refused(Unread)}
            end;
        {ok, #{}} ->
            {error, einval};
        Failed ->
            logger:error("f2fs: the window's info failed: ~0p", [Failed]),
            {error, eio}
    end.

%% Whether a mount asked for in Mode, over a window of Role, is read-write;
%% a read-only answer to a read-write ask is logged with its reason.
writable(read_only, _Role, _Volume) ->
    false;
writable(read_write, Role, #{mode := Mode}) ->
    case {erx_blk_table:read_only(Role), Mode} of
        {false, read_write} -> true;
        {true, _} -> read_only_because(window_read_only);
        {false, {read_only, Reasons}} -> read_only_because(Reasons)
    end.

read_only_because(Reason) ->
    logger:notice("f2fs: mounting read-only: ~0p", [Reason]),
    false.

%% The mount over a map of its own blocks, then its root through the
%% metadata cache of Shares, made once the mount knows the superblock: the answer and
%% Effects with the cache, or the mount's failure and Effects.
rooted(Mount, Shares, Effects) ->
    case mapped(Mount, #{}, Effects) of
        {ok, #{superblock := Super} = Unrooted} ->
            Cache = erx_blk_cache:new(#{kinds => erx_f2fs_core:kinds(Super),
                            shares => maps:with([metadata, data], Shares)}),
            Cached = Effects#{cache => Cache},
            {stepped(fun(Given) -> erx_f2fs_mount:root(Unrooted, Given) end, Cached), Cached};
        Failed ->
            {Failed, Effects}
    end.

%% A mounted volume's state. A read-write one's is its core state, read
%% through the cache, its chain replayed and committed by the mount
%% checkpoint. A read-only one's is the mounted volume, or, when it holds
%% a chain, the read-only view of its core state with the chain replayed
%% in memory, which nothing writes (docs/design-f2fs.md, "Read-only
%% mounts").
mounted_state(#{volume := #{chain := []}} = State, false, _Allowance) ->
    {ok, State};
mounted_state(#{volume := Volume, dirty_share := Share} = State, Writable, Allowance) ->
    case stepped(fun(Given) -> erx_f2fs_core:state(Volume, Share, Given) end, State) of
        {ok, Core0} ->
            case {replayed(State, Core0, Allowance), Writable} of
                {{ok, Core}, true} -> writable_core(State, Core);
                {{ok, Core}, false} -> {ok, State#{volume := erx_f2fs_core:read_only_view(Core)}};
                {{error, _} = Refused, _} -> Refused
            end;
        {error, Failure} when map_get(chain, Volume) =/= [] ->
            unreplayed(Failure);
        {error, Failure} ->
            read_only_because(Failure),
            {ok, State};
        Failed ->
            {error, refused(Failed)}
    end.

%% The mounted volume's state from Core, its chain replayed: its orphans
%% freed, those the replay left among them, and the mount checkpoint
%% written (docs/design-f2fs.md, "Replay").
writable_core(State, Core) ->
    case reaped(State#{core => Core, holds => erx_f2fs_core:no_holds(),
                        verdict => erx_f2fs_clean:no_verdict()}) of
        {ok, #{stuck := Stuck, core := Reaped, holds := Holds} = Freed} when map_size(Stuck) =:= 0 ->
            case erx_f2fs_core:unheld_orphans(Reaped, Holds) of
                [] ->
                    commit(Freed, ordinary);
                Left ->
                    read_only_because({orphans_without_room, Left}),
                    left_read_only(State, Freed)
            end;
        {ok, #{stuck := Stuck}} ->
            logger:error("f2fs: the checkpoint's orphans failed their freeing, {orphan, cause} each: ~w",
                         [maps:to_list(Stuck)]),
            {error, unfreed(maps:values(Stuck))};
        {ended, _State} ->
            {error, eio}
    end.

%% Core with the mount's chain replayed (docs/design-f2fs.md, "Replay"),
%% the nodes and dentry blocks it made dirty admitted against Allowance:
%% {ok, Replayed}, or {error, Errno}: eintegrity for a chain that fails a
%% check, enomem past the allowance, eio for a read or a rule of erXos's
%% own writer. Never {refused, Errno}, which the recovery option formats
%% on: replay is work over state the mount built (docs/design-storage.md,
%% "The recovery option").
replayed(#{volume := #{chain := []}}, Core, _Allowance) ->
    {ok, Core};
replayed(#{volume := Volume} = State, Core, Allowance) ->
    Time = erlang:system_time(nanosecond),
    case pooled(fun(C, Given) -> erx_f2fs_core:replay(C, Volume, Time, Given) end, Core, State) of
        {{ok, Replayed}, _Scanned} ->
            #{nodes := Nodes, file_blocks := Files} = erx_f2fs_core:charge(Replayed),
            case erx_f2fs_mount:admit_replay(Volume, Allowance, Nodes + Files) of
                ok -> {ok, Replayed};
                {error, Over} -> {error, errno(Over)}
            end;
        {{unread, _Runs}, _Core} ->
            {error, eio};
        {{error, Failure}, _Core} ->
            case failed("the chain's replay", Failure) of
                Errno -> {error, Errno}
            end;
        {Short, _Core} ->
            %% The NAT's end: no nid left for a node the chain's path needs.
            logger:error("f2fs: the chain's replay found no free nid: ~0p", [Short]),
            {error, eintegrity}
    end.

%% The refusal of a mount that cannot replay its chain because its state
%% failed to build for Why: {mode, read_only} for a volume that mounts
%% read-only by its features or section count. Serving the checkpoint
%% without the chain would lose every acknowledged fsync it holds.
unreplayed(Why) ->
    logger:error("f2fs: the volume holds a roll-forward chain this mount cannot replay (~0p)", [Why]),
    {error, eintegrity}.

%% Why the mount refuses a volume whose orphans it could not free, from each
%% one's cause: eio when a block read failed for any, as what that block
%% holds is unknown, or a rule of erXos's own writer broke, which says
%% nothing of it, else eintegrity, their blocks having failed a check.
unfreed(Causes) ->
    case lists:member(eio, Causes) of
        true -> eio;
        false -> eintegrity
    end.

%% The read-only volume of a mount that found no room to free its orphans,
%% from State, the mounted volume, and Freed, the state its reaping and
%% cleaning left: State itself, or, when read_only_from/2 answers freeze,
%% the read-only volume of a freezing checkpoint written from Freed.
left_read_only(State, Freed) ->
    case read_only_from(State, Freed) of
        {ok, _Mounted} = Served -> Served;
        {freeze, Last} -> frozen(ticked(Last))
    end.

%% Which state that read-only volume serves: the mounted one, {ok, State},
%% when the cleaning that tried to make room committed nothing, as the
%% medium then still holds that checkpoint whole; else {freeze, Freed}, a
%% freezing checkpoint of what Freed's last commit and the moves after it
%% hold, since that commit may have freed sections the mounted checkpoint
%% names and those moves written over them.
read_only_from(#{volume := #{chain := [_ | _]}}, Freed) ->
    %% The mounted checkpoint lacks the replayed records; only a freezing
    %% checkpoint of Freed serves them.
    {freeze, Freed};
read_only_from(#{volume := #{checkpoint := Mounted}} = State, #{core := Core} = Freed) ->
    case erx_f2fs_core:view(Core) of
        #{checkpoint := Mounted} -> {ok, State};
        #{} -> {freeze, Freed}
    end.

%% Why a mount failed, its errno (errno/1), logged once.
refused({error, {allowance, _} = Failure}) ->
    logger:error("f2fs: the mount passes its allowance: ~0p", [Failure]),
    errno(Failure);
refused({error, {walk, long} = Failure}) ->
    logger:error("f2fs: the volume holds more than ~b matching node blocks after its checkpoint; mount it once "
                 "in Linux, which replays the chain and writes a checkpoint", [erx_f2fs_mount:walk_blocks()]),
    errno(Failure);
refused({unread, _Runs}) ->
    eio;
refused({error, Failure}) ->
    failed("the mount", Failure).

%% The errno of Failure, logged with What, the work that failed, when it
%% is eintegrity or eio; a refusal and a lack of room are a request's
%% ordinary answers.
failed(What, Failure) ->
    case errno(Failure) of
        Errno when Errno =:= eintegrity; Errno =:= eio ->
            logger:error("f2fs: ~s failed (~s): ~0p", [What, Errno, Failure]),
            Errno;
        Errno ->
            Errno
    end.

%% The errno a failure of the mount, the core, the codec or a request
%% answers, the one place the volume decides it. A failure is eintegrity
%% only when it is a check named for blocks read from the medium; whether
%% the recovery option formats is not decided here but by where the
%% failure came from, the mount reader's verdict alone answering
%% {refused, eintegrity} (start_link/2; docs/design-storage.md, "The
%% recovery option"):
%%
%% * eintegrity: a rule the medium's blocks broke, a decoder's (every
%%   {Structure, Rule} of erx_f2fs_codec:failure(), whose rules are its
%%   own) or one of the mount's, the core's or a request's checks;
%% * eio: a rule of erXos's own writer and its callers, which says nothing
%%   certain of the medium (erx_f2fs_core:failure()), and a window shorter
%%   than its volume, a question of the partition table;
%% * enospc: no room; enomem: tables past the allowance;
%% * a refusal's own errno.
%%
%% Every constructor of those types has a clause and no clause matches an
%% unknown structure, so a failure added to a type with no clause here
%% fails erx_f2fs_volume_tests' every_failure_has_an_errno_test, and one
%% that escapes the types ends the volume, which a mount never formats.
-spec errno(erx_f2fs_mount:failure() | erx_f2fs_request:failure()) ->
          eintegrity | eio | enospc | enomem | emlink | enametoolong.
%% The medium's blocks: the decoders' structures. A superblock's or a
%% checkpoint's rule is the codec's or the mount's check of that block.
errno({superblock, _Rule}) -> eintegrity;
errno({checkpoint, _Rule}) -> eintegrity;
errno({Structure, Rule}) when is_atom(Rule),
                              (Structure =:= orphan_block orelse Structure =:= nat_block orelse
                               Structure =:= nat_journal orelse Structure =:= sit_block orelse
                               Structure =:= sit_journal orelse Structure =:= summary_block orelse
                               Structure =:= compact_summary orelse Structure =:= inode orelse
                               Structure =:= direct_node orelse Structure =:= indirect_node orelse
                               Structure =:= dentry_block orelse Structure =:= inline_dentries orelse
                               Structure =:= node_footer) -> eintegrity;
%% The medium's blocks: the mount's checks of the SIT, the root and the walk.
errno({sit, journal_duplicate}) -> eintegrity;
errno({sit, journal_segno}) -> eintegrity;
errno({sit, log_next_block}) -> eintegrity;
errno({sit, log_type}) -> eintegrity;
errno({sit, valid_blocks}) -> eintegrity;
errno({sit, valid_nodes}) -> eintegrity;
errno({root, no_links}) -> eintegrity;
errno({root, no_size}) -> eintegrity;
errno({root, not_directory}) -> eintegrity;
errno({walk, loop}) -> eintegrity;
errno({walk, valid}) -> eintegrity;
errno({walk, long}) -> eintegrity;
errno({replay, _Rule}) -> eintegrity;
%% The medium's blocks: the core's and a request's checks of what they read.
errno({nat, nid}) -> eintegrity;
errno({nat, free}) -> eintegrity;
errno({nat, owner}) -> eintegrity;
errno({nat, block_addr}) -> eintegrity;
errno({nat, journal_nid}) -> eintegrity;
errno({nat, journal_duplicate}) -> eintegrity;
errno({data, block_addr}) -> eintegrity;
errno({data, owner}) -> eintegrity;
errno({data, block_size}) -> eintegrity;
errno({file, size}) -> eintegrity;
errno({file, type}) -> eintegrity;
errno({dir, dot}) -> eintegrity;
errno({dir, blocks}) -> eintegrity;
errno({dir, parent}) -> eintegrity;
errno({orphan, links}) -> eintegrity;
errno({node, offset}) -> eintegrity;
%% erXos's own writer and its callers.
errno({nat, epoch_nid}) -> eio;
errno({sit, valid_bit}) -> eio;
errno({sit, summary}) -> eio;
errno({sit, block_addr}) -> eio;
errno({file, inline}) -> eio;
errno({file, unmapped}) -> eio;
errno({dir, entry}) -> eio;
errno({mode, read_only}) -> eio;
%% The window.
errno({partition, short}) -> eio;
%% Room, memory and refusals.
errno({space, no_free_section}) -> enospc;
errno({space, full}) -> enospc;
errno({allowance, {_Held, _Bytes}}) -> enomem;
errno({refused, enospc}) -> enospc;
errno({refused, emlink}) -> emlink;
errno({refused, enametoolong}) -> enametoolong.

%%% Requests

-doc """
State adopted by the volume process at its mount's outcome: the window's
end watched, which ends the volume, and a read-write volume's checkpoint
timer started.
""".
-spec adopt(map()) -> map().
adopt(#{window := Window} = State) ->
    _ = monitor(process, Window),
    case State of
        #{core := _} -> ticked(State);
        #{} -> State
    end.

-doc """
One request of a grant whose holds are Holder's: {Reply, State1}, or {ended,
Reply, State1} when a write or flush failed and the volume ends with eio.
""".
-spec step(erx_f2fs_request:request(), term(), map()) -> {term(), map()} | {ended, term(), map()}.
step(Request, Holder, State) ->
    case moved(erx_f2fs_request:start(Request, reader(State)), State) of
        {ended, Reply, State1} ->
            {ended, answered(Reply), State1};
        {Answer, #{handles := No} = State1} ->
            {Reply, Opened} = erx_f2fs_request:numbered(Answer, No),
            case reaped(held(placed(Request, Reply) ++ Opened, Holder, State1#{handles := No + 1})) of
                {ok, State2} -> {answered(Reply), cleaning(State2)};
                {ended, State2} -> {ended, answered(Reply), State2}
            end
    end.

%% A request's answer as its client takes it: a step that failed a check of
%% the medium, eintegrity within the volume, answers eio, as one whose block
%% read failed does.
answered({error, eintegrity}) -> {error, eio};
answered(Reply) -> Reply.

%% The walk holds a request's answer places, {Node, walk} each: a walk's
%% and a make's node. The hold of each handle it answers is its number's
%% (erx_f2fs_request:numbered/2).
placed({walk, _Dir, _Name}, {ok, Node, _Qid}) -> [{Node, walk}];
placed({make, _Make}, {ok, Node, _Qid}) -> [{Node, walk}];
placed({make, _Make}, {ok, Node, _Qid, _Handle}) -> [{Node, walk}];
placed(_Request, _Reply) -> [].

%% State with the holds Placed for Holder; a read-only
%% volume keeps none, as nothing on it loses a name.
held([], _Grant, State) ->
    State;
held(Placed, Holder, #{holds := Holds, monitors := Monitors} = State) ->
    Held = lists:foldl(fun({Node, Kind}, H) -> erx_f2fs_core:hold(H, Holder, Node, Kind) end, Holds, Placed),
    %% A grant's owner releases its holds; a process of call/2 is watched.
    Watched = case Monitors of
                  #{Holder := _} -> Monitors;
                  #{} when is_pid(Holder) -> Monitors#{Holder => monitor(process, Holder)};
                  #{} -> Monitors
              end,
    State#{holds := Held, monitors := Watched};
held(_Placed, _Grant, State) ->
    State.

%% What a request reads (erx_f2fs_request:reader/2): a read-write volume's
%% view of its state, else the mounted volume, and its files' versions.
reader(#{core := Core, versions := Versions}) ->
    erx_f2fs_request:reader(erx_f2fs_core:view(Core), version_of(Versions));
reader(#{volume := Volume, versions := Versions}) ->
    erx_f2fs_request:reader(Volume, version_of(Versions)).

%%% File versions

%% The volume's file versions (docs/design-files.md, "Identity and
%% version"), {Stamp, Changed}, read and built only by the four functions
%% below: a file the volume has not changed since its mount, or since
%% Changed was last emptied, has version Stamp, drawn from the domain's
%% counter at the mount, before the volume meets any file, or when Changed
%% was emptied; one it changed since has the value drawn when the step that
%% changed it was adopted, kept in Changed by nid until the file is freed.
%% A file that takes a freed file's nid starts at Stamp, as the freed file
%% may have; its qid differs from the freed file's by the i_generation,
%% which no two inodes at one nid share in the mount's life
%% (docs/design-f2fs.md, "Inodes"), so a qid never names two files,
%% whatever their versions.

%% A mount's versions, Stamp drawn and no file changed.
mount_versions() ->
    case drawn() of
        {ok, Stamp} -> {ok, {Stamp, #{}}};
        {error, eio} -> {error, eio}
    end.

%% Each file's version, from its nid.
version_of({Stamp, Changed}) -> fun(Nid) -> maps:get(Nid, Changed, Stamp) end.

%% Versions with one value drawn for Files, the files a step changed; a
%% step that changed none draws nothing. Changed holds at most
%% f2fs_versions_max files: a step that would pass that makes its value
%% the new Stamp and empties Changed, so every file's version changes,
%% which only makes a client read again what it holds, and no value names
%% two states of a file, as each is drawn once.
drawn_for([], Versions) ->
    {ok, Versions};
drawn_for(Files, {Stamp, Changed}) ->
    case drawn() of
        {ok, Version} ->
            Kept = maps:merge(Changed, maps:from_keys(Files, Version)),
            case map_size(Kept) > ?ERX_F2FS_VERSIONS_MAX of
                true -> {ok, {Version, #{}}};
                false -> {ok, {Stamp, Kept}}
            end;
        {error, eio} ->
            {error, eio}
    end.

%% Versions once file Ino is freed.
freed({Stamp, Changed}, Ino) -> {Stamp, maps:remove(Ino, Changed)}.

%% The domain's next file version; an exhausted counter is reported.
drawn() ->
    case erx_fs_version:draw() of
        {ok, _} = Drawn ->
            Drawn;
        {error, eio} ->
            logger:error("f2fs: the domain's file version counter is exhausted"),
            {error, eio}
    end.

-doc """
State with Holder's forget of a node, {forget, Node}, releasing its walk's
hold, or the clunk of a handle, {clunk, Handle}, that handle's hold, and
every orphan that no longer holds freed: State1, or {ended, State1} when a
checkpoint between the frees failed. A stale node or handle holds nothing
here, so its release changes nothing, and a read-only volume keeps no hold.
""".
-spec release(forget | clunk, term(), term(), map()) -> map() | {ended, map()}.
release(forget, Holder, Node, #{holds := Holds} = State) ->
    after_release(State#{holds := erx_f2fs_core:release(Holds, Holder, Node, walk)});
release(clunk, Holder, Handle, #{holds := Holds} = State) ->
    case erx_f2fs_request:handle_hold(Handle) of
        {Node, Kind} -> after_release(State#{holds := erx_f2fs_core:release(Holds, Holder, Node, Kind)});
        none -> State
    end;
release(_Release, _Holder, _Term, State) ->
    State.

-doc """
A message to the volume process that its owner does not take: {ok, State1},
or {stop, Reason}, the volume's end. A request, checkpoint or unmount of
call/2 is answered to its alias. The window's end ends the volume with eio,
as a failed write does, so no request is answered over a medium it can no
longer reach, an fsync with nothing to commit included. The end of a
process that made requests through call/2 releases its holds, a read-write
volume's tick checkpoints what the epoch holds, and a cleaning step asked
for runs while the cleaner is still due; the window's late answers and
stray messages, a tick's among them, are dropped.
""".
-spec info(term(), map()) -> {ok, map()} | {stop, term()}.
info({?MODULE, Alias, Caller, Request}, State) when is_reference(Alias), is_pid(Caller) ->
    {Reply, Next} = called(Request, Caller, State),
    Alias ! {Alias, Reply},
    Next;
info({timeout, Tick, checkpoint}, #{tick := Tick} = State) ->
    case tick_taken(State) of
        {ok, Committed} -> {ok, Committed};
        {error, _} -> {stop, eio}
    end;
info(clean, #{core := _} = State) ->
    case due_step(State) of
        false -> {ok, State};
        {ended, _State1} -> {stop, eio};
        {_Cleaned, State1} -> {ok, State1}
    end;
info({'DOWN', _Monitor, process, Window, Why}, #{window := Window}) ->
    logger:error("f2fs: the window ended (~0p); the volume ends", [Why]),
    {stop, eio};
info({'DOWN', Monitor, process, Caller, _Why}, #{holds := Holds, monitors := Monitors} = State)
  when map_get(Caller, Monitors) =:= Monitor ->
    continued(after_release(State#{holds := erx_f2fs_core:release_grant(Holds, Caller),
                                   monitors := maps:remove(Caller, Monitors)}));
info(_Message, State) ->
    {ok, State}.

%% A request of call/2 from Caller: its reply and what follows, the volume
%% going on or ending. A test build adds the volume's tests' one hook,
%% {apply, Fun}: Fun run on the state in the volume process, {Reply, State1}.
-ifdef(TEST).
called({apply, Fun}, _Caller, State) ->
    {Reply, State1} = Fun(State),
    {Reply, {ok, State1}};
called(Request, Caller, State) ->
    served(Request, Caller, State).
-else.
called(Request, Caller, State) -> served(Request, Caller, State).
-endif.

served(unmount, _Caller, #{core := _} = State) ->
    case frozen(State) of
        {ok, _Frozen} -> {ok, {stop, normal}};
        {error, _} -> {{error, eio}, {stop, eio}}
    end;
served(unmount, _Caller, _State) ->
    {ok, {stop, normal}};
served({checkpoint, Freeze}, _Caller, #{core := _} = State) ->
    case checkpointed(Freeze, State) of
        {ok, State1} -> {ok, {ok, State1}};
        {error, _} -> {{error, eio}, {stop, eio}}
    end;
served({checkpoint, _Freeze}, _Caller, State) ->
    {ok, {ok, State}};
served({release, Release, Term}, Caller, State) ->
    {ok, continued(release(Release, Caller, Term, State))};
served(Request, Caller, State) ->
    case step(Request, Caller, State) of
        {ended, Reply, _State1} -> {Reply, {stop, eio}};
        {Reply, State1} -> {Reply, {ok, State1}}
    end.

continued({ended, _State}) -> {stop, eio};
continued(State) -> {ok, State}.

after_release(State) ->
    case reaped(State) of
        {ok, State1} -> State1;
        {ended, _State1} = Ended -> Ended
    end.

%% State, with one cleaning step asked for, to run after the requests
%% already waiting, when the cleaner is due, and the verdict kept for the
%% next request (erx_f2fs_clean:due/2).
cleaning(#{core := Core, verdict := Verdict} = State) ->
    {Due, Kept} = erx_f2fs_clean:due(Core, Verdict),
    case Due of
        true -> self() ! clean;
        false -> ok
    end,
    State#{verdict := Kept};
cleaning(State) when not is_map_key(core, State) ->
    State.

%% State with its next checkpoint tick due one period from now, the one
%% tick it answers. A tick over a clean epoch writes nothing, as
%% committed/1 checkpoints only a changed one.
ticked(#{period := Period} = State) ->
    State#{tick => erlang:start_timer(Period, self(), checkpoint)}.

%% What a tick that fell due calls for: a checkpoint, when the epoch changed
%% anything, and the next tick.
tick_taken(State) -> committed(ticked(State)).

%% Every orphan no grant holds freed by reap steps: {ok, State}, or {ended,
%% State} when a checkpoint between the steps failed. An orphan whose
%% freeing failed a check, eintegrity, or a read or a writer's rule, eio
%% (errno/1), joins the stuck
%% ones with its cause, logged,
%% which no request tries again; one the room rule refuses, enospc, stays
%% unheld and is tried again after the next request.
reaped(#{core := Core, holds := Holds} = State) ->
    lists:foldl(fun(Ino, {ok, #{stuck := Stuck} = S}) ->
                        case moved({steps, {reap, Ino}, {reply, ok}}, S) of
                            {ok, #{versions := Versions} = S1} ->
                                {ok, S1#{versions := freed(Versions, Ino)}};
                            {{error, Failed}, S1} when Failed =:= eio; Failed =:= eintegrity ->
                                logger:error("f2fs: orphan ~b stays one: its freeing failed (~0p)", [Ino, Failed]),
                                {ok, S1#{stuck := Stuck#{Ino => Failed}}};
                            {{error, _Refused}, S1} ->
                                {ok, S1};
                            {ended, _Reply, S1} ->
                                {ended, S1}
                        end;
                   (_Ino, Ended) ->
                        Ended
                end, {ok, State}, erx_f2fs_core:unheld_orphans(Core, Holds) -- maps:keys(maps:get(stuck, State)));
reaped(State) ->
    {ok, State}.

%% A request's moves to its answer, each step run through the need loop
%% and the cache trimmed after it.
moved({reply, Reply}, State) ->
    {Reply, State};
moved({failed, Nid, Failure}, State) ->
    {{error, failed(io_lib:format("a request on node ~b", [Nid]), Failure)}, State};
moved(checkpoint, State) ->
    case committed(State) of
        {ok, Committed} -> {ok, Committed};
        {error, _} -> {ended, {error, eio}, State}
    end;
moved({fsync, Ino}, State) ->
    case synced(Ino, State) of
        {ok, Synced} -> {ok, Synced};
        {error, _} -> {ended, {error, eio}, State}
    end;
moved({write, _Ino, _Placed, _Size, _Reply} = Write, State) ->
    stored(fun(S) -> tried(Write, S) end, State);
moved({change, Change, Answer}, State) ->
    case stored(fun(S) -> applied(Change, S) end, State) of
        {{error, _}, _State1} = Refused -> Refused;
        {ended, _Reply, _State1} = Ended -> Ended;
        {Made, State1} -> moved(Answer(Made), State1)
    end;
moved({and_then, First, Next}, State) ->
    case moved(First, State) of
        {{error, _}, _State1} = Refused -> Refused;
        {ended, _Reply, _State1} = Ended -> Ended;
        {_Done, State1} -> moved(Next, State1)
    end;
moved({steps, Change, Next} = Steps, State) ->
    case stored(fun(S) -> applied(Change, S) end, State) of
        {more, State1} -> moved(Steps, State1);
        {done, State1} -> moved(Next, State1);
        Other -> Other
    end;
moved({then, Step}, State) ->
    Reader = reader(State),
    case stepped(fun(Given) -> Step(Reader, Given) end, State) of
        {unread, _Runs} -> {{error, eio}, State};
        Move -> moved(Move, State)
    end.

%% A checkpoint when the epoch changed anything, else nothing to write.
committed(#{core := Core} = State) ->
    case erx_f2fs_core:changed(Core) of
        false -> {ok, State};
        true -> commit(State, ordinary)
    end.

%% The fsync of inode Ino (docs/design-f2fs.md, "fsync"): its record,
%% each phase written and then flushed and the recorded state adopted
%% after the last flush, or a checkpoint when the plan answers one.
synced(Ino, #{core := Core} = State) ->
    case stepped(fun(Given) -> erx_f2fs_plan:fsync(Core, Ino, Given) end, State) of
        checkpoint -> committed(State);
        {ok, Plan, Kinds, Recorded} -> phased(Plan, Kinds, Recorded, State);
        {unread, _Runs} -> {error, eio};
        {error, Failure} -> {error, failed("an fsync's record", Failure)}
    end.

%% The durability facet's checkpoint: with a freeze the freezing one,
%% without one an ordinary checkpoint if the epoch changed anything.
checkpointed(true, State) -> frozen(State);
checkpointed(false, State) -> committed(State).

%% The freezing checkpoint of State (docs/design-f2fs.md, "Freezing"), which
%% an unmount writes too: an
%% unmount checkpoint of whatever its epoch holds, and from its commit a
%% read-only volume, reading the committed state through
%% erx_f2fs_core:read_only_view/1, with no tick and no holds, since no file
%% on it loses a name and no write follows.
frozen(#{core := _} = State) ->
    case commit(State, unmount) of
        {ok, #{core := Core, tick := Tick, monitors := Monitors} = Committed} ->
            _ = erlang:cancel_timer(Tick),
            _ = [demonitor(Monitor, [flush]) || Monitor <- maps:values(Monitors)],
            {ok, (maps:without([core, holds, verdict, tick], Committed))#{volume := erx_f2fs_core:read_only_view(Core),
                                                                monitors := #{}}};
        {error, _} = Failed ->
            Failed
    end.

%% A write or a change tried on the state by Attempt: a write's blocks
%% made dirty, a change made, neither writing a block. The state that
%% leaves is adopted if it is a step the room rule admits
%% (erx_f2fs_core:room/2); else it is tried again after the room rule's
%% drain when it passes the charge or the dirty state's share
%% (drained_room/4), or after each round
%% of foreground cleaning (made_room/4). A
%% step short of nids that the nids freed since the checkpoint would
%% cover (erx_f2fs_core:scan/3) is tried again after a checkpoint, which
%% returns them to the pool and leaves none waiting; one they would not
%% cover, in a life with retired nids, commits what the epoch holds and
%% ends the volume, as a failed write ends it, so the storage domain's
%% restart begins a new life that takes those nids again
%% (docs/design-f2fs.md, "The volume state"). A
%% step past the space the volume offers answers enospc at once, as
%% cleaning frees none of it. Nothing is adopted before the step is
%% admitted.
%%
%% Every step starts at stored/2, which first takes the checkpoint of a tick
%% that fell due while the request ran: a step's start is a boundary a
%% checkpoint may fall on, as a round of cleaning's does, so however many steps a
%% request takes, no tick waits for its answer. The tick's message, left in
%% the mailbox, is a stray once the state names the next tick. A state with
%% no tick, a read-only volume's or a mount's before its checkpoint, has
%% none due. Only the tries after a drain or a round, and attempted/3's own
%% try after the checkpoint a step short of nids asked for, enter
%% attempted/3 directly.
stored(Attempt, #{tick := Tick} = State) ->
    case erlang:read_timer(Tick) of
        false ->
            case tick_taken(State) of
                {ok, Committed} -> attempted(Attempt, Committed, rounds(Committed));
                {error, _} -> {ended, {error, eio}, State}
            end;
        _Left ->
            attempted(Attempt, State, rounds(State))
    end;
stored(Attempt, State) ->
    attempted(Attempt, State, rounds(State)).

%% The rounds of foreground cleaning a step waits for at most: twice the
%% main area's segments, a move of each segment and a checkpoint after
%% it, so a step on a volume too fragmented for cleaning to gain on
%% answers enospc having cleaned the volume about once
%% (docs/design-f2fs.md, "Why a victim exists").
rounds(#{core := Core}) ->
    #{superblock := #{segment_count_main := Segments}} = erx_f2fs_core:view(Core),
    2 * Segments.

attempted(Attempt, State, Rounds) ->
    case Attempt(State) of
        {ok, Core, Files, Reply, State1} ->
            case erx_f2fs_core:room(Core, step) of
                true -> adopted(Core, Files, Reply, State1);
                false -> drained_room(Attempt, Core, State1, Rounds)
            end;
        {checkpoint, State1} ->
            case commit(State1, ordinary) of
                {ok, Committed} -> attempted(Attempt, Committed, Rounds);
                {error, _} -> {ended, {error, eio}, State1}
            end;
        {spent, State1} ->
            logger:notice("f2fs: the mount's free nids are spent but for the ones its life retired; "
                          "the volume ends after this checkpoint"),
            case committed(State1) of
                {ok, Committed} -> {ended, {error, eio}, Committed};
                {error, _} -> {ended, {error, eio}, State1}
            end;
        Refused ->
            Refused
    end.

%% The room rule's drain (docs/design-f2fs.md, "The room rule"): a step
%% the rule refused, Core the state it would leave, waits for a drain of
%% the epoch's dirty data blocks when Core passes the charge or the dirty
%% state's share (erx_f2fs_core:within_bounds/1), and is tried again on
%% the drained state. The drain is a step of the volume's
%% own, which the rule admits as any other and which writes its runs
%% before the drained state is adopted, with no flush: its blocks lie at
%% addresses no checkpoint names until the next one flushes them. A drain
%% never adds to the charge or the share's count of blocks, so a step it
%% leaves still past them finds no dirty data the next time. A step past
%% them with no dirty data, or whose drain the rule refuses, waits for a
%% checkpoint, which empties the dirty state, not a round of cleaning,
%% whose moves would only add to it; a step refused within both, for
%% want of free sections, or whose drain has no free section, waits for
%% a round of cleaning or a checkpoint (made_room/4).
drained_room(Attempt, Core, #{core := Before} = State, Rounds) ->
    case not erx_f2fs_core:within_bounds(Core) andalso
             stepped(fun(Given) -> erx_f2fs_plan:drain(Before, data, Given) end, State) of
        {ok, [_ | _] = Runs, Kinds, Drained} ->
            case erx_f2fs_core:room(Drained, step) andalso written(Runs, drained_kinds(Drained, Kinds), State) of
                false -> made_room(Attempt, State, Rounds, fun committed_round/1);
                {ok, Written} -> attempted(Attempt, Written#{core := Drained}, Rounds);
                {error, eio} -> {ended, {error, eio}, State}
            end;
        {unread, _Runs} -> {{error, eio}, State};
        {error, {space, _}} -> made_room(Attempt, State, Rounds, fun room_round/1);
        {error, Failure} -> {{error, failed("the room rule's drain", Failure)}, State};
        {ok, [], _Kinds, _Drained} -> made_room(Attempt, State, Rounds, fun committed_round/1);
        false -> made_room(Attempt, State, Rounds, fun room_round/1)
    end.

%% The step the rule refused tried again after each Round that made room,
%% a round of foreground cleaning (room_round/1) or a checkpoint
%% (committed_round/1), at most Rounds rounds; enospc when a round can
%% make none or the rounds have passed, eio when a round's block read the
%% window refused.
made_room(_Attempt, State, 0, _Round) ->
    {{error, enospc}, State};
made_room(Attempt, State, Rounds, Round) ->
    case Round(State) of
        {made, State1} -> attempted(Attempt, State1, Rounds - 1);
        {stuck, State1} -> {{error, enospc}, State1};
        {unread, State1} -> {{error, eio}, State1};
        {ended, State1} -> {ended, {error, eio}, State1}
    end.

%% One round of foreground cleaning: a cleaning step while the cleaner is
%% due; else, or when the step can make no room, a checkpoint of what the
%% epoch holds, which frees the sections cleaning emptied and empties the
%% charge; stuck when there is nothing to commit either, unread when a
%% block read the window refused. A victim passed over makes no room, so
%% the round goes on with the next; each pass adds a section to the
%% passed ones, so a round passes over at most every section once.
room_round(State) ->
    case due_step(State) of
        {cleaned, State1} -> {made, State1};
        {passed, State1} -> room_round(State1);
        {ended, _State1} = Ended -> Ended;
        {unread, _State1} = Unread -> Unread;
        false -> committed_round(State);
        {stuck, State1} -> committed_round(State1)
    end.

committed_round(#{core := Core} = State) ->
    case erx_f2fs_core:changed(Core) andalso commit(State, ordinary) of
        false -> {stuck, State};
        {ok, Committed} -> {made, Committed};
        {error, _} -> {ended, State}
    end.

%% One cleaning step over State while the cleaner is due, else false: the
%% one way to a cleaning step, in the background and in a round alike.
due_step(#{core := Core} = State) ->
    erx_f2fs_clean:due(Core) andalso cleaned(State).

%% One cleaning step over State (docs/design-f2fs.md, "The cleaner"):
%% {cleaned, State1} when it moved blocks, written before the state that
%% holds them is adopted, or took the checkpoint the cleaner asked for;
%% {passed, State1} when it passed over a victim that failed a check,
%% logged; {stuck, State1} when it can make no room, with no victim, no
%% free section for its moves or a state the rule does not admit for
%% cleaning; {unread, State1} when the window refused a block read;
%% {ended, State1} when a write or a flush failed.
cleaned(#{core := Core} = State) ->
    case stepped(fun(Given) -> erx_f2fs_clean:step(Core, Given) end, State) of
        {ok, {moved, Writes, Next}} ->
            case erx_f2fs_core:room(Next, cleaning) andalso written(Writes, kinds(Next, data), State) of
                false -> {stuck, State};
                {ok, Written} -> {cleaned, Written#{core := Next}};
                {error, eio} -> {ended, State}
            end;
        {ok, checkpoint} ->
            case commit(State, ordinary) of
                {ok, Committed} -> {cleaned, Committed};
                {error, _} -> {ended, State}
            end;
        {ok, _NoMove} ->
            {stuck, State};
        {error, Failure, Passed} ->
            logger:error("f2fs: the cleaner passes over section ~w, which failed a check: ~0p",
                         [gb_sets:to_list(gb_sets:subtract(erx_f2fs_core:passed(Passed), erx_f2fs_core:passed(Core))),
                          Failure]),
            {passed, State#{core := Passed}};
        {unread, _Runs} ->
            {unread, State}
    end.

%% The core's state after the write, its blocks dirty and none of them
%% written: a drain writes them later (docs/design-f2fs.md, "Dirty file
%% blocks"). The state every answer leaves is the core with the scans
%% that ran for the step (pooled/3).
tried({write, Ino, Placed, Size, Reply}, #{core := Core} = State) ->
    Time = erlang:system_time(nanosecond),
    {Answer, Scanned} = pooled(fun(Pooled, Given) -> erx_f2fs_core:write(Pooled, Ino, Placed, Size, Time, Given) end,
                               Core, State),
    Kept = State#{core := Scanned},
    case Answer of
        {ok, {Files, Written}} -> {ok, Written, Files, Reply, Kept};
        checkpoint -> {checkpoint, Kept};
        spent -> {spent, Kept};
        {unread, _Runs} -> {{error, eio}, Kept};
        {error, Failure} -> {{error, failed("making a write's blocks dirty", Failure)}, Kept}
    end.

%% A change made on the core's state: the state it leaves, the files it
%% changed and its answer, with no block to write; a failure answers its
%% errno (errno/1) and a failed read eio. Every answer leaves the core
%% with the scans that ran for the change (pooled/3).
applied(Change, #{core := Core} = State) ->
    Time = erlang:system_time(nanosecond),
    {Answer, Scanned} = pooled(fun(Pooled, Given) -> erx_f2fs_core:change(Pooled, Change, Time, Given) end,
                               Core, State),
    Kept = State#{core := Scanned},
    case Answer of
        {ok, {Made, Files, Changed}} -> {ok, Changed, Files, Made, Kept};
        checkpoint -> {checkpoint, Kept};
        spent -> {spent, Kept};
        {unread, _Runs} -> {{error, eio}, Kept};
        {error, Failure} -> {{error, failed("a change", Failure)}, Kept}
    end.

%% A step's state adopted and its answer given, once a version is drawn
%% for Files, the files it changed; a counter that can draw no version
%% refuses the step eio, adopting nothing.
adopted(Core, Files, Reply, #{versions := Versions} = State) ->
    case drawn_for(Files, Versions) of
        {ok, Drawn} -> {Reply, State#{versions := Drawn, core := Core}};
        {error, eio} -> {{error, eio}, State}
    end.

%%% Checkpoints and writes

%% The checkpoint of Kind of State's core (erx_f2fs_plan:kind()): the plan,
%% each phase written and then flushed, and the committed state adopted
%% after the last flush: {ok, State}, or {error, Reason}, eio for a block
%% read, write or flush that failed or for a commit that spent the mount's
%% life (lived/2), else the errno of the plan's failure (errno/1).
commit(#{core := Core} = State, Kind) ->
    case stepped(fun(Given) -> planned(Core, Kind, Given) end, State) of
        {ok, Plan, Kinds, Committed} ->
            case phased(Plan, Kinds, Committed, State) of
                {ok, State2} -> lived(Kind, State2);
                Failed -> Failed
            end;
        {unread, _Runs} ->
            {error, eio};
        {error, Failure} ->
            {error, failed("a checkpoint's plan", Failure)}
    end.

%% {ok, State} for a committed State whose mount's life goes on, else eio
%% (erx_f2fs_core:spent/1): the volume ends after that ordinary commit, as
%% a failed write ends it, and the storage domain's restart begins a new
%% life (docs/design-f2fs.md, "The volume state" and "Inodes"). An
%% unmount or freezing commit leaves the volume read-only, making no inode,
%% so its life ends there anyway.
lived(Kind, State) when Kind =/= ordinary ->
    {ok, State};
lived(ordinary, #{core := Core} = State) ->
    case erx_f2fs_core:spent(Core) of
        false ->
            {ok, State};
        epochs ->
            logger:notice("f2fs: the mount's 2^32 epochs are spent; the volume ends after this checkpoint"),
            {error, eio}
    end.

%% Plan's phases written, each then flushed, and Core, the state once the
%% last flush is answered, adopted: {ok, State}, or {error, eio} for a write
%% or a flush that failed, with nothing adopted. A block of a data segment
%% enters the cache as the kind Drained, the plan's drain, gives its address.
phased(Plan, Drained, Core, State) ->
    KindOf = drained_kinds(Core, Drained),
    case lists:foldl(fun(Phase, {ok, S}) -> flushed(written(Phase, KindOf, S));
                        (_Phase, Failed) -> Failed
                     end, {ok, State}, Plan) of
        {ok, State1} -> {ok, State1#{core := Core}};
        Failed -> Failed
    end.

-ifdef(TEST).
%% The checkpoint plan of Core, which a host test may replace by a fun of
%% three arguments in persistent term {erx_f2fs_volume, plan}, to answer a
%% failure no medium leads the plan to, such as a rule of its own writer.
planned(Core, Kind, Blocks) ->
    (persistent_term:get({?MODULE, plan}, fun erx_f2fs_plan:checkpoint/3))(Core, Kind, Blocks).
-else.
planned(Core, Kind, Blocks) -> erx_f2fs_plan:checkpoint(Core, Kind, Blocks).
-endif.

%% Writes, {Address, Block} each, sent to the window, each run of
%% contiguous blocks as requests of at most max_blocks, all before the
%% first answer is taken. Each block of a run the window answered ok
%% replaces the cache's entry there as the kind Kinds gives its address,
%% each block of a refused run leaves no entry, and the cache trims after
%% each run it admits, so a checkpoint's blocks never pass its share at once.
written(Writes, Kinds, #{window := Window, max_blocks := MaxBlocks, cache := Cache} = State) ->
    Requests = [{First, Count, Bytes, gen_server:send_request(Window, {write, First * ?SECTORS_PER_BLOCK, Bytes})}
                || {First, Count, Bytes} <- write_runs(lists:keysort(1, Writes), MaxBlocks)],
    Answers = [{First, Count, Bytes, gen_server:receive_response(Id, infinity)}
               || {First, Count, Bytes, Id} <- Requests],
    lists:foreach(fun({First, _Count, Bytes, {reply, ok}}) ->
                          [erx_blk_cache:written(Cache, Address, Kinds(Address), Block)
                           || {Address, Block} <- erx_f2fs_plan:blocks([{First, Bytes}])],
                          erx_blk_cache:trim(Cache);
                     ({First, Count, _Bytes, _Refused}) ->
                          erx_blk_cache:discarded(Cache, First, Count)
                  end, Answers),
    case [{First, Count} || {First, Count, _Bytes, Answer} <- Answers, Answer =/= {reply, ok}] of
        [] ->
            {ok, State};
        Failed ->
            logger:error("f2fs: writing blocks failed, {first, count} each: ~0p", [Failed]),
            {error, eio}
    end.

%% A flush after written blocks; a medium that cannot flush keeps no
%% order, as docs/design-storage.md records.
flushed({ok, #{window := Window} = State}) ->
    case gen_server:call(Window, flush, infinity) of
        ok -> {ok, State};
        {error, enotsup} -> {ok, State};
        Failed ->
            logger:error("f2fs: a flush failed: ~0p", [Failed]),
            {error, eio}
    end;
flushed(Failed) ->
    Failed.

%% Sorted writes as requests {First, Count, Bytes} of at most Max blocks:
%% single blocks at contiguous addresses joined, and a run a plan's drain
%% joined already (erx_f2fs_plan:drain/3) cut by reference, never joined
%% again.
write_runs([], _Max) -> [];
write_runs([{First, Bytes} | Rest], Max) when byte_size(Bytes) > ?BLOCK_SIZE ->
    Count = byte_size(Bytes) div ?BLOCK_SIZE,
    [{First + At, min(Max, Count - At), binary:part(Bytes, At * ?BLOCK_SIZE, min(Max, Count - At) * ?BLOCK_SIZE)}
     || At <- lists:seq(0, Count - 1, Max)] ++ write_runs(Rest, Max);
write_runs([{First, Block} | Rest], Max) -> write_runs(First, 1, [Block], Rest, Max).

write_runs(First, Count, Run, [{Next, Block} | Rest], Max)
  when Next =:= First + Count, Count < Max, byte_size(Block) =:= ?BLOCK_SIZE ->
    write_runs(First, Count + 1, [Block | Run], Rest, Max);
write_runs(First, Count, Run, Rest, Max) ->
    [{First, Count, iolist_to_binary(lists:reverse(Run))} | write_runs(Rest, Max)].

%% The mount's Step run over Blocks, a map of its own, until it answers,
%% each need's blocks read and added. A read the window refuses ends the
%% loop with {unread, Runs}, a tag no step answers.
mapped(Step, Blocks, Effects) ->
    case Step(Blocks) of
        {need, Addresses} ->
            case read_blocks(lists:usort(Addresses), Effects) of
                {ok, Got} -> mapped(Step, maps:merge(Blocks, maps:from_list(Got)), Effects);
                {unread, _Runs} = Failed -> Failed
            end;
        Answer ->
            Answer
    end.

%% Step run against the cache until it answers, each need's blocks read and
%% admitted as the kind it names, then the cache trimmed: its answer, or
%% {unread, Runs} when the window refused a read. Every block a need names
%% is one the cache holds no bytes of, since the step found none there.
stepped(Step, #{cache := Cache} = Effects) ->
    Answer = cached(Step, Cache, Effects),
    erx_blk_cache:trim(Cache),
    Answer.

%% Step of Core run as stepped/2 runs it, through erx_f2fs_core:pooled/3,
%% whose scan steps fill the free nid pool when the step runs short: its
%% answer and Core with those scans.
pooled(Step, Core, Effects) ->
    erx_f2fs_core:pooled(Step, Core, fun(Run) -> stepped(Run, Effects) end).

cached(Step, Cache, Effects) ->
    case Step(Cache) of
        {need, Needs} ->
            case read_blocks(lists:usort([Address || {Address, _Kind} <- Needs]), Effects) of
                {ok, Got} ->
                    Read = maps:from_list(Got),
                    lists:foreach(fun({Address, _Kind} = Need) ->
                                          erx_blk_cache:admit(Cache, Need, maps:get(Address, Read))
                                  end, Needs),
                    cached(Step, Cache, Effects);
                {unread, _Runs} = Failed ->
                    Failed
            end;
        Answer ->
            Answer
    end.

%% The kind each block a plan of Core writes enters the cache as, a data
%% segment's the kind Drained, the plan's drain, gives its address, data
%% where it gives none.
drained_kinds(Core, Drained) ->
    fun(Address) -> erx_f2fs_core:written_kind(Core, Address, maps:get(Address, Drained, data)) end.

%% The kind each block a plan of Core writes enters the cache as, a data
%% segment's Data.
kinds(Core, Data) -> fun(Address) -> erx_f2fs_core:written_kind(Core, Address, Data) end.

%% The blocks at Addresses, sorted, read through the window: each run of
%% contiguous blocks as requests of at most MaxBlocks, all sent before the
%% first answer is taken.
read_blocks(Addresses, #{window := Window, max_blocks := MaxBlocks}) ->
    Requests = [{First, Count, gen_server:send_request(Window, {read, First * ?SECTORS_PER_BLOCK,
                                                                Count * ?SECTORS_PER_BLOCK})}
                || {First, Count} <- runs(Addresses, MaxBlocks)],
    Answers = [{First, Count, gen_server:receive_response(Id, infinity)}
               || {First, Count, Id} <- Requests],
    case [{First, Count} || {First, Count, Answer} <- Answers, not full_read(Answer, Count)] of
        [] ->
            {ok, erx_f2fs_plan:blocks([{First, Bytes} || {First, _Count, {reply, {ok, Bytes}}} <- Answers])};
        Failed ->
            logger:error("f2fs: reading blocks failed, {first, count} each: ~0p", [Failed]),
            {unread, Failed}
    end.

full_read({reply, {ok, Bytes}}, Count) -> byte_size(Bytes) =:= Count * ?BLOCK_SIZE;
full_read(_Answer, _Count) -> false.

%% Sorted addresses as runs {First, Count} of contiguous blocks, each at
%% most Max long.
runs([], _Max) -> [];
runs([First | Rest], Max) -> runs(First, 1, Rest, Max).

runs(First, Count, [Next | Rest], Max) when Next =:= First + Count, Count < Max ->
    runs(First, Count + 1, Rest, Max);
runs(First, Count, Rest, Max) ->
    [{First, Count} | runs(Rest, Max)].
