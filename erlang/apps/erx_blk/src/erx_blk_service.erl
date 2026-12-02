%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The block driver's partition process (docs/design-storage.md, "The block driver" and
%% "The boot medium's table"), under erx_blk_sup after the device process. It reads the
%% five records of the partition table through erx_blk, admits them with
%% erx_blk_table:admit/2, and starts one window, erx_blk_window, per partition the layout
%% names: the boot-selection record's, boot A's, boot B's, the vault's and the data
%% partition's. A table that differs from the layout in anything but
%% the data partition's length, a medium too small for the layout, a record the device
%% does not return and a machine without a block device each leave the service with no
%% window and one line in the kernel log naming why: the driver serves none of such a
%% medium.
%%
%% Once the table is admitted, it also starts the windows the boot value decides, which
%% erx_blk_table:booted/1 derives from the -erx_record boot words the domain library
%% gives the block device's holder: the read-only system window on the booted slot's
%% system partition (docs/design-fiasco.md, "The booted slot"), which reads no
%% manifest and is started only in the holder given a system_image record; the
%% read-only record_volume window on the whole record partition, started in the holder
%% whose system_image record names it, whatever the slot, for erx_storage_login_keys;
%% and a read-only window on each EROFS image of the booted slot that the release's manifest
%% gives the system domain, of role
%% {image, Name}, which erx_blk_image places from the slot and the manifest. A boot with
%% no slot, an unknown boot, serves neither; so does a boot value the reader refuses,
%% which is one line of the log, as is each image refused. Nothing mounts an image
%% window: only erx_storage_system opens an image on a window, the `system` window with
%% its layout (Erx::ErofsReads). In a storage domain, whose namespace holds no manifest,
%% the read fails and no image is served, which is one line of the log.
%%
%% The windows are linked to the service, which does not trap exits, so a window that
%% crashes takes the service and its other windows with it, and so, through erx_blk_sup,
%% which restarts nothing, the storage domain; its restart reads the table again and
%% starts new windows.
%%
%% Before the table it reads the first boot's fresh sector (docs/design-storage.md, "The
%% first boot"), which erx_blk_table:flags/1 decodes into the partitions whose flags it
%% sets, and block 0 of each flagged partition, and nothing more when no flag is set;
%% erx_blk_table:fresh/2
%% keeps of the flags those whose block 0 is the partition stamp whole, the partitions
%% whose volumes this installation has not made yet. A read of the sector that fails
%% names no partition, as a malformed sector does, a block 0 that does not read or differs
%% from the stamp makes its partition not fresh, and the table is admitted as at every
%% boot. When the data partition is fresh, the process first sets it to the medium's
%% grown end (grown/4, "The table's rewrite"), so its window is born at its final length.
%% The flags and the fresh partitions are this process's own state, the one place
%% they are held: a window answers its info's fresh from here, and its clear_fresh/1 asks
%% this process to clear its flag. Both are asked of the window by its pid, which the
%% process looks up among the windows it started, so a process that is not the vault's or
%% the data partition's window reads no flag of theirs and clears none, whatever its
%% message says: a guard against a mistake, since the driver's domain, which may hold any
%% window, is the boundary. A window's fresh is asked of fresh/2 again at each ask,
%% over block 0 read anew, so a finished format, whose last write replaced the stamp,
%% ends the window's freshness whether or not its clear followed. The process is the sector's one writer after the packer, and only
%% clears, and only a fresh partition's flag: it writes the sector naming the flags it
%% holds less that one, a flag whose stamp is gone kept as it names nothing, through the
%% driver's one write path, where the trial rule (U4) applies once built, flushes, reads
%% the sector back and drops the flag from its state only once the bytes read back are
%% those written. A clear that fails at any of the three answers an error and keeps the
%% flag, so the window stays fresh; the sector then holds whatever the failed write left,
%% which the next boot reads. Clears are served one call at a time, each from the flags
%% held then, so the vault's and the data partition's cannot undo each other.
%%
%% window/1 is where a window's pid is handed out, to any caller in the driver's domain and
%% for any role. It is the seam the device service replaces: that service names each
%% client's windows by role and hands their pids out as grants, the boot, system A,
%% system B and record windows to the slot writer alone and the system window to the
%% manifest's holder of it (PW1).
%%
%% Where the medium is not served, window/1 answers this process's own reading of why
%% (serve/1), the one place that is decided: none for no device and for a verdict on the
%% medium reached with every device step of admission answering, which never changes at
%% this boot (a capacity too small for the layout, a record that differs from it, a mix a
%% cut left), as for a role with no window, so the asker has no tree; and {error, Reason}
%% for a device that failed, a refusal of the table after a device step that failed among
%% them (weigh/1), which ends the asker for its domain's paced restart to retry. A reason
%% admission does not tag as a verdict is taken for a device failure, so a new kind of
%% refusal retries rather than leaving a tree silently absent.

-module(erx_blk_service).
-behaviour(gen_server).

-export([start_link/0, window/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

-include("generated/erx_abi.hrl").

%% The table is read after init/1 returns, so the boot does not wait on the device; a
%% call made before then waits for it (call_timeout/0).

%% The flags the fresh sector set when it was read, less those cleared since, and of them
%% the fresh partitions, those whose block 0 held the stamp.
-type first_boot() :: {Flags :: erx_blk_table:fresh(), Fresh :: erx_blk_table:fresh()}.
%% served maps each role to its window and holds the first boot's flags; refused holds
%% window/1's answer for a medium that is not served (serve/1).
-type state() :: admitting
               | {served, #{erx_blk_table:role() => pid()}, first_boot()}
               | {refused, none | {error, term()}}.

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% The window on the partition of Role; none when this boot has no such window, the
%% role's or the medium's, which no restart of the asker changes; or the error of a
%% device that failed or a service that did not answer, which the asker's paced restart
%% retries (serve/1).
-spec window(erx_blk_table:role()) -> {ok, pid()} | none | {error, term()}.
window(Role) ->
    case whereis(?MODULE) of
        undefined -> {error, no_service};
        Pid -> try gen_server:call(Pid, {window, Role}, call_timeout()) catch exit:_ -> {error, no_service} end
    end.

%% How long admission takes at most: the capacity, the fresh sector, each block 0 a sector
%% a request, the records read, at most one write of each (only three are ever written), a
%% flush and the records read again, every request bounded by erx_blk's own call timeout,
%% and a margin.
call_timeout() ->
    Blocks = lists:sum([Sectors || Role <- [vault, data], {_Start, Sectors} <- [erx_blk_table:block_zero(Role)]]),
    (3 + 3 * length(erx_blk_table:records()) + Blocks) * ?ERX_BLK_CALL_TIMEOUT_MS + 30000.

init([]) ->
    {ok, admitting, {continue, admit}}.

handle_continue(admit, admitting) ->
    {noreply, serve(admit())}.

-spec serve({ok, [erx_blk_table:window()], pos_integer(), first_boot()} | {error, term()}) -> state().
serve({ok, Windows, MaxSectors, FirstBoot = {Flags, Fresh}}) ->
    {Slot, System} = booted(erx_blk_table:booted(erx_device_record:records())),
    Booted = System ++ image_windows(Slot),
    Served = maps:from_list([{Role, start_window(Window, MaxSectors)}
                             || Window = {Role, _Start, _Sectors} <- Windows ++ Booted]),
    log("partition table admitted; ~b windows", [map_size(Served)]),
    Fresh =/= [] andalso log("fresh partitions: ~w", [Fresh]),
    Flags =/= Fresh andalso log("flags without their stamp, not fresh: ~w", [Flags -- Fresh]),
    {served, Served, FirstBoot};
%% no_device is either a machine without a disk, a configuration that has no line, or a disk
%% erx_blk refused, which erx_blk has already logged: either way, no second line here.
%% A verdict on the medium, which weigh/1 tagged where erx_blk_table gave it with every
%% device step answering, never changes at this boot, so window/1 answers none
%% (docs/design-recovery.md, "The ladder": a device that can never work is final). Every
%% other reason is a device that failed, an atom of erx_blk's, a read that failed or a
%% refusal after a failed step, or one admission does not tag, and window/1 answers it as
%% the error it is, so the asker ends and its paced restart retries rather than leaving a
%% tree silently absent.
serve({error, no_device}) ->
    {refused, none};
serve({error, {medium, Verdict}}) ->
    log("the medium is not served: ~0p", [Verdict]),
    {refused, none};
serve({error, Reason}) ->
    log("the medium is not served: ~0p", [Reason]),
    {refused, {error, Reason}}.

%% Every window's client is in the driver's own domain, the one window/1 hands it to.
start_window(Window, MaxSectors) ->
    {ok, Pid} = erx_blk_window:start_on_partition(Window, {MaxSectors, own_domain}),
    Pid.

%% The booted slot and its system window, with a refused boot value's or system_image
%% record's line in the log.
booted({Slot, System, ok}) ->
    {Slot, System};
booted({Slot, System, {error, bad_boot}}) ->
    log("no system window or image is served: bad_boot", []),
    {Slot, System};
booted({Slot, System, {error, {bad_device_record, Reason}}}) ->
    log("no system window is served: ~s", [Reason]),
    {Slot, System}.

%% The windows on the booted slot's images (erx_blk_image). The manifest is read only on a
%% boot that has a slot.
image_windows(none) ->
    [];
image_windows(Slot) ->
    slot_images(Slot, file:read_file(manifest_path())).

slot_images(Slot, {ok, Manifest}) ->
    case erx_blk_image:windows(Manifest, Slot) of
        {ok, Windows, Refused} ->
            lists:foreach(fun({Name, Why}) -> log("image ~s is not served: ~0p", [Name, Why]) end, Refused),
            Windows;
        {error, Reason} ->
            log("no image is served: ~0p", [Reason]),
            []
    end;
slot_images(_Slot, {error, Reason}) ->
    log("no image is served: the manifest: ~0p", [Reason]),
    [].

%% The archive's manifest as the system domain's namespace shows it: the release slice
%% at / holds the archive's files under system/ (liberx/release.c), so the ABI's path
%% loses that prefix.
manifest_path() ->
    <<"system/", Path/binary>> = ?ERX_SYSTEM_MANIFEST_PATH_BYTES,
    <<"/", Path/binary>>.

%% The capacity and the most sectors a request carries, then the fresh sector, then the
%% records at the sectors the layout fixes, then the table, answered with the windows it
%% admits, that most and the flags the fresh sector names (admission/1), weighed once
%% against the device steps of this admission that failed (weigh/1).
admit() ->
    weigh(admission([])).

%% Admission's steps. Each that can stop answers {ok, Value, Failed} to go on or {error,
%% Reason, Failed} to stop, and each that cannot, read_flags/1 and read_blocks/2, answers
%% {Value, Failed}, where Failed is this admission's record of the device steps that failed so
%% far: every device step is a request made through step/2, the one funnel, which alone
%% adds to the record, so no step that fails is left out of it. A refusal of
%% erx_blk_table's stops tagged table (table/2), for weigh/1; a failed request admission
%% cannot go on without, the capacity's or a record's read, stops with its failure; one it
%% goes on without, the fresh sector's read, a block 0's, or the rewrite's write or flush,
%% leaves its failure in the record only.
admission(Failed0) ->
    maybe
        {ok, #{capacity := Capacity, max_sectors := MaxSectors}, Failed1} ?= step(info, Failed0),
        {ok, ok, Failed2} ?= table(erx_blk_table:check_capacity(Capacity), Failed1),
        {Flags, Failed3} = read_flags(Failed2),
        {Blocks, Failed4} = read_blocks(Flags, Failed3),
        {ok, Read, Failed5} ?= read_records(erx_blk_table:records(), [], Failed4),
        {ok, {Records, Fresh}, Failed6} ?= grown(Capacity, Read, erx_blk_table:fresh(Flags, Blocks), Failed5),
        {ok, Windows, Failed7} ?= table(erx_blk_table:admit(Capacity, Records), Failed6),
        {ok, {Windows, MaxSectors, {Flags, Fresh}}, Failed7}
    end.

%% Admission's answer for serve/1, with a refusal of erx_blk_table's weighed against the
%% record of the device steps that failed, the one place this is decided. With none
%% failed the refusal is a verdict on the medium, final at this boot, tagged medium. After
%% a failed step the table refused may be that failure's, a mix a failed rewrite write
%% left or one a failed read kept the rewrite from mending, so the refusal is that
%% failure's, which serve/1 answers as an error for the domain's paced restart to retry
%% (docs/design-recovery.md, "The ladder": a device that failed climbs, never final).
%% Every value in a refusal is an atom of this driver's or an integer, never bytes the
%% medium holds.
weigh({ok, {Windows, MaxSectors, FirstBoot}, _Failed}) -> {ok, Windows, MaxSectors, FirstBoot};
weigh({error, {table, Verdict}, []}) -> {error, {medium, Verdict}};
weigh({error, {table, Verdict}, Failed}) -> {error, {failed, lists:reverse(Failed), Verdict}};
weigh({error, Reason, _Failed}) -> {error, Reason}.

%% erx_blk_table's answer as an admission step; its refusal, which is of what the medium
%% holds (it refuses nothing else), stops tagged table.
table(ok, Failed) -> {ok, ok, Failed};
table({ok, Value}, Failed) -> {ok, Value, Failed};
table({error, Verdict}, Failed) -> {error, {table, Verdict}, Failed}.

%% The table's rewrite (docs/design-storage.md, "The table's rewrite"): the records to
%% admit and the fresh partitions. Only a fresh data partition is rewritten, never one
%% whose flag alone is set: the records erx_blk_table:grow/2 derives for the grown end are
%% written, flushed once, and the five records are read again, so admission takes what the
%% medium holds after the flush, not what was meant to be written. The rewrite writes
%% neither the fresh sector nor block 0, so a cut during it leaves the partition fresh for
%% the next boot, whose rewrite mends whatever mix of records the cut left.
%%
%% A fresh data window always ends at the grown end: after a rewrite the partition stays
%% fresh only when every write and the flush answered ok and the records read back need no
%% further rewrite. Anything else, a write the trial rule (U4) refuses, a failed flush or
%% writes the device acknowledged and lost, leaves it not fresh at this boot, so no volume
%% is made shorter than the medium allows; the flag stays for the next boot. The records
%% read back are admitted as they are: the table as found when nothing was written, and a
%% refused mix when a write failed after another was taken, which the record holds and
%% so is retried (weigh/1): the domain's restart finds the partition still fresh and its
%% rewrite mends the mix.
grown(Capacity, Read, Fresh, Failed) ->
    case lists:member(data, Fresh) andalso erx_blk_table:grow(Capacity, Read) of
        false ->
            {ok, {Read, Fresh}, Failed};
        {ok, _DataSectors, []} ->
            {ok, {Read, Fresh}, Failed};
        {ok, DataSectors, Writes} ->
            {Written, Failed1} = rewrite([{write, Sector, Bytes} || {Sector, Bytes} <- Writes] ++ [flush], Failed),
            maybe
                {ok, Records, Failed2} ?= read_records(erx_blk_table:records(), [], Failed1),
                Settled = {Written, erx_blk_table:grow(Capacity, Records)},
                {ok, {Records, settled(Settled, DataSectors, Fresh)}, Failed2}
            end;
        {error, _Verdict} = Refused ->
            table(Refused, Failed)
    end.

%% The fresh partitions after a rewrite, from its answer and the rewrite the records read
%% back would still need.
settled({ok, {ok, _DataSectors, []}}, DataSectors, Fresh) ->
    log("data partition set to ~b MiB, the medium's grown end", [DataSectors div ?ERX_MEDIUM_ERASE_SECTORS]),
    Fresh;
settled({Written, _Again}, _DataSectors, Fresh) ->
    log("data partition not set to the medium's grown end (~w); it is not fresh", [not_settled(Written)]),
    Fresh -- [data].

not_settled(ok) -> lost;
not_settled({error, Reason}) -> Reason.

%% The rewrite's requests in turn, its writes, a sector a request, then its flush, stopping
%% at the first that fails: ok or that failure, and the record.
rewrite([], Failed) ->
    {ok, Failed};
rewrite([Op | Rest], Failed) ->
    case step(Op, Failed) of
        {ok, ok, Failed1} -> rewrite(Rest, Failed1);
        {error, Reason, Failed1} -> {{error, Reason}, Failed1}
    end.

%% The flags the fresh sector sets, and the record: no flag when the read failed, which is
%% one line of the log.
read_flags(Failed) ->
    case step({read, erx_blk_table:fresh_place()}, Failed) of
        {ok, Sector, Failed1} ->
            {erx_blk_table:flags(Sector), Failed1};
        {error, Reason, Failed1} ->
            log("the fresh sector does not read (~w); no partition is fresh", [Reason]),
            {[], Failed1}
    end.

%% Block 0 of each partition of Flags, by role, read a sector a request, which every
%% device's max_sectors admits, and the record; a block 0 that does not read is left out,
%% which is one line of the log.
read_blocks(Flags, Failed) ->
    lists:foldl(fun(Role, {Blocks, Failed0}) ->
                        case read_block(Role, erx_blk_table:block_zero(Role), <<>>, Failed0) of
                            {ok, Block, Failed1} -> {Blocks#{Role => Block}, Failed1};
                            {error, _Reason, Failed1} -> {Blocks, Failed1}
                        end
                end, {#{}, Failed}, Flags).

read_block(_Role, {_Sector, 0}, Read, Failed) ->
    {ok, Read, Failed};
read_block(Role, {Sector, Left}, Read, Failed) ->
    case step({read, Sector}, Failed) of
        {ok, Bytes, Failed1} ->
            read_block(Role, {Sector + 1, Left - 1}, <<Read/binary, Bytes/binary>>, Failed1);
        {error, Reason, _Failed1} = Unread ->
            log("~w partition's block 0 does not read (~w); it is not fresh", [Role, Reason]),
            Unread
    end.

%% Clears Role's flag of Flags: writes the sector naming the rest, flushes and reads it
%% back, answering the rest only when the bytes read back are those written; erofs is the
%% write path's refusal, and anything else that fails is eio.
clear(Role, Flags) ->
    Left = Flags -- [Role],
    Place = erx_blk_table:fresh_place(),
    Sector = erx_blk_table:fresh_sector(Left),
    maybe
        ok ?= catch_exit(fun() -> erx_blk:write(Place, Sector) end),
        ok ?= catch_exit(fun erx_blk:flush/0),
        {ok, Sector} ?= catch_exit(fun() -> erx_blk:read(Place, 1) end),
        {ok, Left}
    else
        {error, erofs} -> {error, erofs};
        _Failed -> {error, eio}
    end.

%% The records at the sectors the layout fixes, by name, a sector a request; a record that
%% does not read stops admission with its name.
read_records([], Read, Failed) ->
    {ok, lists:reverse(Read), Failed};
read_records([{Name, Sector} | Rest], Read, Failed) ->
    case step({read, Sector}, Failed) of
        {ok, Bytes, Failed1} -> read_records(Rest, [Bytes | Read], Failed1);
        {error, Reason, Failed1} -> {error, {read, Name, Reason}, Failed1}
    end.

%% The one funnel of admission's device steps: the request Op made of erx_blk, as an
%% admission step whose failure is added to the record Failed. A request that exits fails
%% as no_answer and a reason that is not an atom of erx_blk's as device, so every value in
%% the record is an atom or an integer, never bytes the medium holds.
step(Op, Failed) ->
    case catch_exit(fun() -> request(Op) end) of
        {ok, Value} ->
            {ok, Value, Failed};
        {error, Answer} ->
            Reason = device(Answer),
            {error, Reason, [{step_name(Op), Reason} | Failed]}
    end.

%% Each request of erx_blk by its operation, answering {ok, Value} or {error, Reason}: a
%% write's or the flush's ok is {ok, ok}, so an answer of a shape its operation never gives
%% crashes step/2.
request(info) -> erx_blk:info();
request({read, Sector}) -> erx_blk:read(Sector, 1);
request({write, Sector, Bytes}) -> done(erx_blk:write(Sector, Bytes));
request(flush) -> done(erx_blk:flush()).

done(ok) -> {ok, ok};
done({error, _Reason} = Failed) -> Failed.

%% The record's name of each operation, one clause each, so no bytes a write carries enter
%% the record and an operation added without its name crashes rather than leaks.
step_name(info) -> info;
step_name({read, Sector}) -> {read, Sector};
step_name({write, Sector, _Bytes}) -> {write, Sector};
step_name(flush) -> flush.

device(Reason) when is_atom(Reason) -> Reason;
device(_Reason) -> device.

catch_exit(Fun) ->
    try Fun() catch exit:_ -> {error, no_answer} end.

%% The role of the window whose pid is Caller, or none for a process that is not one.
caller_role(Caller, Windows) ->
    case [Role || Role := Pid <- Windows, Pid =:= Caller] of
        [Role] -> Role;
        [] -> none
    end.

%% The calling window's fresh flag, and its clear, the window known by its pid. A window
%% is fresh while its partition was fresh at admission and its block 0, read again at
%% each ask, is still the stamp, so once a format's last write has replaced the stamp no
%% later ask answers fresh, whether or not the clear followed. Only a partition fresh at
%% admission has its flag cleared, so a clear from any other window or process, or of a
%% flag already cleared, is einval.
handle_call(fresh, {Caller, _Tag}, State = {served, Windows, {_Flags, Fresh}}) ->
    Asked = [Role || Role <- Fresh, Role =:= caller_role(Caller, Windows)],
    %% No admission runs here, so the record of failed steps is dropped.
    {Blocks, _Failed} = read_blocks(Asked, []),
    {reply, erx_blk_table:fresh(Asked, Blocks) =/= [], State};
handle_call(clear_fresh, {Caller, _Tag}, State = {served, Windows, {Flags, Fresh}}) ->
    Role = caller_role(Caller, Windows),
    case lists:member(Role, Fresh) andalso clear(Role, Flags) of
        false ->
            {reply, {error, einval}, State};
        {ok, Left} ->
            log("~w partition is no longer fresh", [Role]),
            {reply, ok, {served, Windows, {Left, Fresh -- [Role]}}};
        {error, Reason} ->
            log("~w partition's fresh flag is not cleared: ~w", [Role, Reason]),
            {reply, {error, Reason}, State}
    end;
handle_call({window, Role}, _From, State = {served, Windows, _FirstBoot}) ->
    case Windows of
        #{Role := Pid} -> {reply, {ok, Pid}, State};
        #{} -> {reply, none, State}
    end;
handle_call({window, _Role}, _From, State = {refused, Answer}) ->
    {reply, Answer, State};
handle_call(_Other, _From, State) ->
    {reply, {error, badarg}, State}.

handle_cast(_Other, State) ->
    {noreply, State}.

%% A stray message is dropped unlogged, so no sender fills the log with terms it chose.
handle_info(_Other, State) ->
    {noreply, State}.

%% One line of the kernel log.
log(Format, Arguments) ->
    _ = erx_log:debug(["erx_blk_service: ", io_lib:format(Format, Arguments)]),
    ok.
