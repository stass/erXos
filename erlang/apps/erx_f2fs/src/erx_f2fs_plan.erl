%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_plan).
-moduledoc """
F2FS's checkpoint plan (docs/design-f2fs.md, "Checkpoints"): a pure
function from erx_f2fs_core's state to the blocks a checkpoint writes, in
phases, and the state once it has committed. The volume process writes
each phase and then flushes, and adopts the committed state only once
the last flush is answered, so an address enters the state only after
its block's write is answered and the commit block is written only after
a flush answered after every write it covers (orderings 1 and 2 of "The
durable view is never overwritten").

The first phase holds, each in address order: the dirty file blocks,
data and dentry blocks alike, which drain/3 allocates in the warm data
log in file order and sets in their slots, each run of contiguous blocks
joined once;
the dirty nodes, direct nodes and inodes before indirect nodes, each
allocated in the warm node log with its footer completed there: the
committed version with the committed CRC in its upper 32 bits, the
log's next block, and no fsync or dentry mark ([F 43]); the NAT blocks
holding an entry the epoch changed or the journal kept, and the SIT
blocks holding a segment the epoch changed or the journal kept, each
whole into the copy the committed version bitmap does not select, its
bit flipped ([F 34], [F 38]); the SSA block of every unpublished summary
whose segment is not one of the new checkpoint's logs ([F 45]); and the
new pack, in the pack the committed checkpoint is not in, but for its
last block: the header, its payload, the orphan blocks, the current data
logs' three summaries and, at an unmount checkpoint, the current node
logs' three ([F 20]). The second phase is that last block, the header's copy
([F 22]). The volume writes only two logs, warm node and warm data
(docs/design-f2fs.md, "Scope: features and forms"), so every node goes
to the first and every file block to the second.

The header carries the version one above the committed one, the
counters, the six logs' next blocks, every log LFS, CRC_RECOVERY,
ORPHAN_PRESENT exactly when orphans exist, UMOUNT exactly at an unmount
checkpoint, FSCK and QUOTA_NEED_FSCK when the committed checkpoint had
them, and the free segments: those with no valid block that are not a
log's ([T 74]). The journals are empty and the pack's summaries are in
the normal form. After an ordinary checkpoint the node logs' summaries
are rebuilt from their footers by the next read-write mount ([F 31]); an
unmount checkpoint, the volume's last write, carries them, as Linux's
does.

A failure is {Structure, Rule}, a NAT block's read failing its decoder,
or {space, no_free_section} when a log cannot take a section.

fsync/3 is an fsync's plan (docs/design-f2fs.md, "fsync"): the decision
between a record and a checkpoint, fsync_route/1, a pure function of the
facts erx_f2fs_core:fsync_facts/3 reads from the epoch, and for a record
its two phases, a flush after each, and the state once the second
flush is answered. The first phase holds the file's dirty data blocks,
drained into the warm data log, and in the warm node log its dirty
direct nodes, unmarked, and at the address its inode block, the
commit block, takes, that block's pre-image: the commit block with every
bit of its footer's cp_ver inverted, which no walk matches ([R 50]). The
second phase is the commit block over it, with the fsync mark, and the
dentry mark when the file was created since the checkpoint and has no
record yet in the epoch ([R 43-44]). Each footer's marks are set from
those facts, never kept from a block a read decoded. Once the record is
durable its nodes live at its blocks and are clean
(erx_f2fs_core:recorded/4).
""".

-export([checkpoint/3, need/1, fsync_route/1, recorded_nodes/0, fsync/3, drain/3, blocks/1]).
-export_type([plan/0, kind/0]).

-include("generated/erx_abi.hrl").

-define(BLOCK_SIZE, (1 bsl ?ERX_F2FS_LOG_BLOCK_SIZE)).
-define(BLOCKS_PER_SEG, (1 bsl ?ERX_F2FS_LOG_BLOCKS_PER_SEG)).
-define(LOG_TYPES, ?ERX_F2FS_SIT_TYPES).
-define(WARM_DATA, 1).
-define(WARM_NODE, (?ERX_F2FS_LOG_HOT_NODE + 1)).
-define(LOGS_PER_KIND, 3).
%% The flags a checkpoint keeps from the one before it ([R 27]).
-define(KEPT_FLAGS, (?ERX_F2FS_CP_FSCK bor ?ERX_F2FS_CP_QUOTA_NEED_FSCK)).

-doc """
What a checkpoint is: ordinary, or the unmount checkpoint a freeze or an
unmount writes, after which the volume writes nothing.
""".
-type kind() :: ordinary | unmount.

-doc """
A plan's phases, a flush after each, each the writes it makes in address
order: {First, Bytes}, Bytes a whole number of blocks from address First,
one block or a run a drain joined (drain/3); blocks/1 answers them block
by block.
""".
-type plan() :: [[{non_neg_integer(), binary()}]].

-doc "The kind each block a drain wrote enters the cache as, by address.".
-type kinds() :: #{non_neg_integer() => data | dentry}.

-doc """
The free sections the next checkpoint takes, need in the room rule
(docs/design-f2fs.md, "The room rule"): the larger of those its blocks
take as checkpoint/3 allocates them, the charge's file blocks, data and
dentry blocks alike, in the warm data log and then its nodes in the warm
node log, and those a mount
after a cut during it takes, the warm node log moved past the nodes it
wrote and the block the walk reads after them (erx_f2fs_core:cut_taken/3),
the chain the epoch's records left among them, and then what that
mount's own checkpoint writes for the chain, its share of the charge,
counted in the warm node log past them. At that mount the warm data log, which the walk never reads, resumes
where the committed checkpoint left it, which the allocator never leaves
at a section's end, and the logs the volume does not write stay where
they are, so neither takes a section. One more than the free sections
when the logs cannot take what they need. Each is counted from the
logs' offsets in their sections and the counts of the charge
(erx_f2fs_core:taken/3), so need allocates no block and costs the same
whatever the epoch holds.
""".
-spec need(erx_f2fs_core:state()) -> non_neg_integer().
need(State) ->
    Free = erx_f2fs_core:free_count(State),
    #{nodes := Nodes, file_blocks := Files, chain := Chain} = erx_f2fs_core:charge(State),
    Running = erx_f2fs_core:taken(State, ?WARM_DATA, Files) + erx_f2fs_core:taken(State, ?WARM_NODE, Nodes),
    Mount = erx_f2fs_core:cut_taken(State, ?WARM_NODE, Nodes + Chain),
    min(Free + 1, max(Running, Mount)).

-doc """
Whether an fsync whose file and epoch Facts describe writes a record or
waits for a checkpoint (docs/design-f2fs.md, "fsync"). A record when all
of these hold, else a checkpoint, which is always a correct answer:

* the file is a regular file whose data is not inline, which replay
  refuses, of one link, none of whose names was
  linked, moved or removed since the checkpoint, so its committed entry,
  or the one replay makes from its i_name and i_pino, is its only name;
* when it was created since the checkpoint, its parent was not, and the
  committed tree held no entry of its name in that parent, so replaying
  the record's dentry mark removes no name;
* no node of it was freed since the checkpoint, since a chain can replace
  a dnode but not remove one;
* the blocks valid at the checkpoint and those allocated in the epoch
  number at most user_block_count ([R 41]);
* the epoch's charge, with the record's, stays within
  erx_f2fs_core:charge_bound/0, so the mount checkpoint after a cut fits
  ("The room rule").
""".
-spec fsync_route(erx_f2fs_core:fsync_facts()) -> record | checkpoint.
fsync_route(#{regular := Regular, inline := Inline, links := Links, names_changed := NamesChanged,
              freed := Freed, created := Created, recorded := Recorded, record_nodes := Nodes,
              blocks := Blocks, user_blocks := User, charge := Charge}) ->
    Record = Regular andalso not Inline andalso Links =:= 1 andalso not NamesChanged
        andalso replays_no_name_away(Created) andalso not Freed andalso Blocks =< User
        andalso Charge + record_charge(Nodes, dentry_mark(Created, Recorded)) =< erx_f2fs_core:charge_bound(),
    case Record of
        true -> record;
        false -> checkpoint
    end.

replays_no_name_away(none) -> true;
replays_no_name_away(#{parent_created := ParentCreated, name_held := NameHeld}) ->
    not ParentCreated andalso not NameHeld.

%% Whether a file's record carries the dentry mark: when the file was
%% created since the checkpoint and no record of it was written since
%% ([R 43-44]).
dentry_mark(none, _Recorded) -> false;
dentry_mark(#{}, Recorded) -> not Recorded.

-doc """
The most record nodes an epoch's chain holds: the epoch's charge bound
over a record node's share of it (record_charge/2), since fsync_route/1
writes a record only while the epoch's charge, its records' shares
among it, stays within the bound ("The room rule"). The mount keeps at
most these of a chain erXos wrote (erx_f2fs_mount:worst/1).
""".
-spec recorded_nodes() -> pos_integer().
recorded_nodes() -> erx_f2fs_core:charge_bound() div record_charge(1, false).

%% The record's share of the charge ("The room rule"): three blocks for
%% each of its node blocks, the node and the two indirect nodes a new path
%% can need at the mount checkpoint after a cut, and eight for its dentry
%% mark: the parent's dentry blocks, nodes and inode when its directory
%% grows a level, and the entry and inode of a name it replaces.
record_charge(Nodes, Marked) ->
    3 * Nodes + case Marked of
                    true -> 8;
                    false -> 0
                end.

-doc """
The fsync of inode Ino in State from Blocks, the metadata cache: {ok,
Plan, Kinds, Recorded}, a record's two phases, the kinds of the data
blocks it drains (drain/3) and the state once Plan's last flush is
answered, an empty Plan when no node of the file is dirty;
checkpoint when fsync_route/1 answers a checkpoint, or the record's
state fails the room rule (erx_f2fs_core:room/2) or finds no section;
{need, Needs}; or {error, Failure}.
""".
-spec fsync(erx_f2fs_core:state(), non_neg_integer(), erx_f2fs_core:blocks()) ->
          {ok, plan(), kinds(), erx_f2fs_core:state()} | checkpoint | {need, [erx_f2fs_core:need()]} |
          {error, erx_f2fs_core:failure()}.
fsync(State, Ino, Blocks) ->
    try
        Facts = result(erx_f2fs_core:fsync_facts(State, Ino, Blocks)),
        case fsync_route(Facts) of
            checkpoint -> checkpoint;
            record -> record(State, Ino, Facts, Blocks)
        end
    catch
        throw:{?MODULE, need, Addresses} -> {need, Addresses};
        throw:{?MODULE, failure, {space, no_free_section}} -> checkpoint;
        throw:{?MODULE, failure, Failure} -> {error, Failure}
    end.

%% A record of Ino's file: its dirty data blocks drained, then its dirty
%% direct nodes and its inode, each placed in the warm node log and moved
%% there by set_node/5, so the epoch read after every placement holds what
%% each block encodes, as a checkpoint's nodes are. A file with a dirty
%% data block has a dirty node, the one holding the block's slot.
record(State0, Ino, #{created := Created, recorded := Recorded}, Blocks) ->
    #{nodes := Dirty} = erx_f2fs_core:dirty(State0),
    Direct = [Node || {_Nid, direct, Of} = Node <- Dirty, Of =:= Ino],
    case Direct =:= [] andalso not lists:keymember(Ino, 1, Dirty) of
        true ->
            {ok, [], #{}, State0};
        false ->
            {Runs, Kinds, Drained} = drain_blocks(State0, {file, Ino}, Blocks),
            State1 = held_dirty(Drained, Ino, Blocks),
            {Places, State2} = lists:mapfoldl(fun(N, S) -> node(N, S, Blocks) end, State1,
                                              Direct ++ [{Ino, inode, Ino}]),
            #{volume := #{superblock := Super, checkpoint := Committed}, nodes := Nodes} =
                erx_f2fs_core:epoch(State2),
            Values = maps:from_list(Nodes),
            Marked = dentry_mark(Created, Recorded),
            Marks = ?ERX_F2FS_NODE_MARK_FSYNC bor case Marked of
                                                        true -> ?ERX_F2FS_NODE_MARK_DENTRY;
                                                        false -> 0
                                                    end,
            {DnodePlaces, [{Ino, Commit, CommitNext}]} = lists:split(length(Direct), Places),
            Encoded = fun(Nid, Next, NodeMarks) ->
                              erx_f2fs_core:encode_node(Super, completed(maps:get(Nid, Values),
                                                                         fun(F) -> footer(F, Committed, Next, NodeMarks) end))
                      end,
            DnodeWrites = [{Address, Encoded(Nid, Next, 0)} || {Nid, Address, Next} <- DnodePlaces],
            CommitBlock = Encoded(Ino, CommitNext, Marks),
            Nids = [Nid || {Nid, _Address, _Next} <- Places],
            Recorded1 = erx_f2fs_core:recorded(State2, Ino, Nids, record_charge(length(Nids), Marked), Marked),
            case erx_f2fs_core:room(Recorded1, step) of
                true -> {ok, [lists:keysort(1, [{Commit, pre_image(CommitBlock)} | Runs ++ DnodeWrites]),
                              [{Commit, CommitBlock}]], Kinds, Recorded1};
                false -> checkpoint
            end
    end.

%% State with inode Ino dirty, its value the one held, so the record
%% encodes it from the epoch as it does the file's dirty direct nodes.
held_dirty(State, Ino, Blocks) ->
    case result(erx_f2fs_core:held_node(State, Ino, Blocks)) of
        #{dirty := true} -> State;
        #{dirty := false, value := Value} -> erx_f2fs_core:put_node(State, Ino, Value)
    end.

%% A commit block's pre-image: the block with every bit of its footer's
%% cp_ver ([F 43]) inverted, so it matches the epoch under none of the
%% walk's three rules ([R 50]) and differs from the commit block only
%% inside its last sector.
pre_image(Block) ->
    At = byte_size(Block) - ?ERX_F2FS_NODE_FOOTER_SIZE + ?ERX_F2FS_NODE_FOOTER_OFF_CP_VER,
    <<Head:At/binary, CpVer:64, Tail/binary>> = Block,
    <<Head/binary, (bnot CpVer band (1 bsl 64 - 1)):64, Tail/binary>>.

-doc """
The checkpoint of State of Kind from Blocks, the metadata cache: {ok,
Plan, Kinds, Committed}, the kinds of the blocks its drain writes
(drain/3) and the state once Plan's last flush is answered, {need,
Needs} naming the NAT and SSA blocks it needs and their kinds, or {error, Failure}.
""".
-spec checkpoint(erx_f2fs_core:state(), kind(), erx_f2fs_core:blocks()) ->
          {ok, plan(), kinds(), erx_f2fs_core:state()} | {need, [erx_f2fs_core:need()]} |
          {error, erx_f2fs_core:failure()}.
checkpoint(State0, Kind, Blocks) ->
    try
        #{nodes := Dirty} = erx_f2fs_core:dirty(State0),
        {Runs, Kinds, State1} = drain_blocks(State0, all, Blocks),
        {Leaves, Indirect} = lists:partition(fun({_Nid, NodeKind, _Ino}) -> NodeKind =/= indirect end, Dirty),
        {NodePlaces, State2} = lists:mapfoldl(fun(N, S) -> node(N, S, Blocks) end, State1,
                                              Leaves ++ Indirect),
        %% Placing changes no dirty value but the file block addresses set
        %% in their owners: every node moves from NEW_ADDR or a real address to a
        %% real one, which changes no count, so the epoch read after every
        %% placement holds what each block encodes.
        #{volume := #{superblock := Super, pack := Pack, checkpoint := Committed},
          nodes := Nodes} = Epoch = erx_f2fs_core:epoch(State2),
        NodeValues = maps:from_list(Nodes),
        %% erx-seed: f2fs-node-write-before
        NodeWrites = [{Address, erx_f2fs_core:encode_node(Super, completed(maps:get(Nid, NodeValues),
                                                                           fun(Footer) -> footer(Footer, Committed, Next, 0) end))}
                      || {Nid, Address, Next} <- NodePlaces],
        {NatWrites, NatBitmap} = nat(Epoch, Blocks),
        {SitWrites, SitBitmap} = sit(Epoch),
        Header = header(Epoch, Kind, NatBitmap, SitBitmap),
        %% erx-seed: f2fs-checkpoint-live-pack
        NewPack = other_pack(Super, Pack),
        PackBlocks = erx_f2fs_codec:encode_pack(Super, Header, maps:get(orphans, Epoch),
                                                pack_summaries(Epoch, Kind)),
        {Body, [{Last, Copy}]} = lists:split(length(PackBlocks) - 1, lists:enumerate(NewPack, PackBlocks)),
        Phase1 = lists:keysort(1, Runs ++ NodeWrites ++ NatWrites ++ SitWrites ++
                                  ssa(Epoch) ++ Body),
        {ok, Read} = decode_header(Super, PackBlocks),
        %% erx-seed: f2fs-checkpoint-copy
        {ok, [Phase1, [{Last, Copy}]], Kinds, erx_f2fs_core:committed(State2, Read, NewPack)}
    catch
        throw:{?MODULE, need, Addresses} -> {need, Addresses};
        throw:{?MODULE, failure, Failure} -> {error, Failure}
    end.

-doc """
The drain of State from Blocks (docs/design-f2fs.md, "Dirty file
blocks"), the one plan part that writes dirty file blocks: those Which
names, every one for all, the data blocks for data and file Ino's data
blocks for {file, Ino}, each given the warm data log's next address in
file order, by inode and then by block, and set in its slot by
erx_f2fs_core:drained/5. {ok, Runs, Kinds, Drained}: each run of
contiguous addresses the log gave as {First, Bytes}, its blocks joined
once by join/1, a run ending only where the log moves to another
section; the kind of each block by address; and the state with every
block at its address, no longer dirty. Else {need, Needs} or {error,
Failure}, {space, no_free_section} when the log can take no section.
""".
-spec drain(erx_f2fs_core:state(), all | data | {file, non_neg_integer()}, erx_f2fs_core:blocks()) ->
          {ok, [{non_neg_integer(), binary()}], kinds(), erx_f2fs_core:state()} |
          {need, [erx_f2fs_core:need()]} | {error, erx_f2fs_core:failure()}.
drain(State, Which, Blocks) ->
    try drain_blocks(State, Which, Blocks) of
        {Runs, Kinds, Drained} -> {ok, Runs, Kinds, Drained}
    catch
        throw:{?MODULE, need, Addresses} -> {need, Addresses};
        throw:{?MODULE, failure, Failure} -> {error, Failure}
    end.

%% The drain/3 of a plan that holds it, {Runs, Kinds, Drained}, its needs
%% and failures thrown to that plan's own answer.
drain_blocks(State0, Which, Blocks) ->
    {Placed, State} = lists:mapfoldl(fun(Block, S) -> placed(Block, S, Blocks) end, State0,
                                     erx_f2fs_core:file_blocks(State0, Which)),
    {[{First, join([Value || {_Address, _Kind, Value} <- Run])} || [{First, _, _} | _] = Run <- runs(Placed)],
     maps:from_list([{Address, Kind} || {Address, Kind, _Value} <- Placed]), State}.

%% A dirty file block given the warm data log's next address: {Address,
%% Kind, Value}, and the state with its slot set there and the block
%% no longer dirty (erx_f2fs_core:drained/5).
placed({{Owner, Index}, Kind, _Ino, Value}, State, Blocks) ->
    {[Address], State1} = allocate(State, ?WARM_DATA),
    {{Address, Kind, Value}, result(erx_f2fs_core:drained(State1, Owner, Index, Address, Blocks))}.

%% Placed blocks, in the order the log gave their addresses, as runs of
%% contiguous addresses.
runs([]) -> [];
runs([First | Rest]) -> runs([First], Rest).

runs([{Last, _, _} | _] = Run, [{Next, _, _} = Block | Rest]) when Next =:= Last + 1 -> runs([Block | Run], Rest);
runs(Run, Rest) -> [lists:reverse(Run) | runs(Rest)].

-doc """
Writes, {First, Bytes} each, Bytes whole blocks from address First, as
{Address, Block} for each of their blocks, each block a sub-binary of its
write, not a copy.
""".
-spec blocks([{non_neg_integer(), binary()}]) -> [{non_neg_integer(), binary()}].
blocks(Writes) -> [Block || {First, Bytes} <- Writes, Block <- split(First, Bytes)].

split(_Address, <<>>) -> [];
split(Address, <<Block:?BLOCK_SIZE/binary, Rest/binary>>) -> [{Address, Block} | split(Address + 1, Rest)].

%% A run's dirty values as the one binary its requests write, the one
%% place a drain joins blocks.
join(Values) -> iolist_to_binary(Values).

%% A dirty node given an address in the warm node log: {Nid, Address,
%% Next}, Next the log's next block, read after the allocation, which its
%% footer names; and the state with its NAT entry set. Its block is
%% encoded once every node is placed, from the epoch's one reading.
node({Nid, _Kind, Ino}, State, Blocks) ->
    {[Address], State1} = allocate(State, ?WARM_NODE),
    Next = lists:nth(?WARM_NODE + 1, erx_f2fs_core:logs(State1)),
    %% erx-seed: f2fs-node-nat-entry
    {{Nid, Address, Next}, result(erx_f2fs_core:set_node(State1, Nid, Ino, Address, Blocks))}.

%% A node's value with its footer completed by Complete.
completed({inode, #{footer := Footer} = Inode}, Complete) -> {inode, Inode#{footer := Complete(Footer)}};
completed({Kind, Body, Footer}, Complete) -> {Kind, Body, Complete(Footer)}.

%% A node's footer completed for its block at the log's position before
%% Next: the committed version with the committed CRC in its upper 32 bits,
%% Next, and Marks, the fsync and dentry marks it carries, set whatever the
%% held footer had.
footer(#{flag := Flag} = Footer, #{checkpoint_ver := Version, crc := Crc}, Next, Marks) ->
    Footer#{flag := Flag band bnot (?ERX_F2FS_NODE_MARK_FSYNC bor ?ERX_F2FS_NODE_MARK_DENTRY) bor Marks,
            cp_ver := Version bor (Crc bsl 32), next_blkaddr := Next}.

allocate(State, Type) ->
    case erx_f2fs_core:allocate(State, Type, 1) of
        {ok, Addresses, State1} -> {Addresses, State1};
        {error, enospc} -> fail({space, no_free_section})
    end.

%% Each NAT block holding an entry the epoch changed or the journal kept:
%% its selected copy's entries with those over them, into the other copy.
nat(#{volume := #{superblock := Super, checkpoint := #{nat_version_bitmap := Bitmap} = Header},
      nat := Entries}, Blocks) ->
    PerBlock = ?ERX_F2FS_NAT_ENTRIES_PER_BLOCK,
    Grouped = group(fun({Nid, _}) -> Nid div PerBlock end, Entries),
    Current = [erx_f2fs_codec:current_block(nat, Super, Header, Index) || {Index, _} <- Grouped],
    Read = result(erx_f2fs_core:forms(Blocks, nat, Current)),
    %% erx-seed: f2fs-nat-block-current
    Writes = [{erx_f2fs_codec:table_block(nat, Super, 1 - erx_f2fs_codec:bit(Bitmap, Index), Index),
               erx_f2fs_codec:encode_nat_block(
                 lists:foldl(fun({Nid, Entry}, Acc) -> replace(Acc, Nid rem PerBlock, Entry) end,
                             decoded(erx_f2fs_codec:nat_block(Block)), Changed))}
              || {{Index, Changed}, Block} <- lists:zip(Grouped, Read)],
    {Writes, flip(Bitmap, [Index || {Index, _} <- Grouped])}.

%% Each SIT block holding a segment the epoch changed or the journal kept,
%% from the state's SIT, into the other copy.
sit(#{volume := #{superblock := Super, checkpoint := #{sit_version_bitmap := Bitmap}, sit := Sit},
      sit_segments := Segments}) ->
    PerBlock = ?ERX_F2FS_SIT_ENTRIES_PER_BLOCK,
    Indices = lists:usort([Segno div PerBlock || Segno <- Segments]),
    %% erx-seed: f2fs-sit-block-current
    Writes = [{erx_f2fs_codec:table_block(sit, Super, 1 - erx_f2fs_codec:bit(Bitmap, Index), Index),
               erx_f2fs_codec:encode_sit_block(
                 [erx_f2fs_sit:get(Segno, Sit)
                  || Segno <- lists:seq(Index * PerBlock,
                                        min(erx_f2fs_sit:segments(Sit), (Index + 1) * PerBlock) - 1)])}
              || Index <- Indices],
    {Writes, flip(Bitmap, Indices)}.

%% The SSA block of every unpublished summary whose segment is not one of
%% the new checkpoint's logs ([F 45]).
ssa(#{volume := #{superblock := #{ssa_blkaddr := Ssa, main_blkaddr := Main}, sit := Sit},
      logs := Logs, summaries := Summaries}) ->
    LogSegments = [(A - Main) div ?BLOCKS_PER_SEG || A <- Logs],
    [{Ssa + Segno, erx_f2fs_codec:encode_summary_block(Entries, summary_type(erx_f2fs_sit:get(Segno, Sit)))}
     || {Segno, Entries} <- Summaries, not lists:member(Segno, LogSegments)].

summary_type(#{type := Type}) when Type >= ?ERX_F2FS_LOG_HOT_NODE -> ?ERX_F2FS_SUMMARY_NODE;
summary_type(#{}) -> ?ERX_F2FS_SUMMARY_DATA.

%% The pack's summaries in the normal form: the current data logs', hot,
%% warm and cold, and at an unmount checkpoint the current node logs' after
%% them ([F 20]).
pack_summaries(#{logs := Logs} = Epoch, Kind) ->
    {Data, Node} = lists:split(?LOGS_PER_KIND, Logs),
    DataSummaries = [log_summary(Epoch, A, ?ERX_F2FS_SUMMARY_DATA) || A <- Data],
    NodeSummaries = case Kind of
                        ordinary -> [];
                        unmount -> [log_summary(Epoch, A, ?ERX_F2FS_SUMMARY_NODE) || A <- Node]
                    end,
    DataSummaries ++ NodeSummaries.

%% The summary block of the log whose next block is Address; every log's
%% segment has its entry in the state, from the mount on (erx_f2fs_core).
log_summary(#{volume := #{superblock := #{main_blkaddr := Main}}, summaries := Summaries}, Address, Type) ->
    {_Segno, Entries} = lists:keyfind((Address - Main) div ?BLOCKS_PER_SEG, 1, Summaries),
    erx_f2fs_codec:encode_summary_block(Entries, Type).

header(#{volume := #{superblock := #{main_blkaddr := Main}, checkpoint := Committed, sit := Sit},
         logs := Logs, counts := Counts, orphans := Orphans}, Kind, NatBitmap, SitBitmap) ->
    #{checkpoint_ver := Version, ckpt_flags := Flags, cur_node_segno := NodeSegnos,
      cur_node_blkoff := NodeOffsets, cur_data_segno := DataSegnos,
      cur_data_blkoff := DataOffsets, alloc_type := Alloc} = Committed,
    Positions = [{(A - Main) div ?BLOCKS_PER_SEG, (A - Main) rem ?BLOCKS_PER_SEG} || A <- Logs],
    {Data, Node} = lists:split(?LOGS_PER_KIND, Positions),
    %% The segments with no valid block, less the logs' among them ([T 74]).
    LogSegments = lists:usort([Segno || {Segno, _} <- Positions]),
    EmptyLogs = [Segno || Segno <- LogSegments, maps:get(valid_blocks, erx_f2fs_sit:get(Segno, Sit)) =:= 0],
    Free = erx_f2fs_sit:empty(Sit) - length(EmptyLogs),
    maps:merge(Committed,
               %% The next version, modulo 2^64 as versions wrap ([F 22]).
               Counts#{checkpoint_ver => (Version + 1) band (1 bsl 64 - 1),
                       free_segment_count => Free,
                       cur_node_segno => over([S || {S, _} <- Node], NodeSegnos),
                       cur_node_blkoff => over([O || {_, O} <- Node], NodeOffsets),
                       cur_data_segno => over([S || {S, _} <- Data], DataSegnos),
                       cur_data_blkoff => over([O || {_, O} <- Data], DataOffsets),
                       alloc_type => binary:copy(<<?ERX_F2FS_ALLOC_LFS>>, byte_size(Alloc)),
                       ckpt_flags => ?ERX_F2FS_CP_CRC_RECOVERY bor (Flags band ?KEPT_FLAGS) bor
                           case Orphans of
                               [] -> 0;
                               _ -> ?ERX_F2FS_CP_ORPHAN_PRESENT
                           end bor
                           case Kind of
                               ordinary -> 0;
                               unmount -> ?ERX_F2FS_CP_UMOUNT
                           end,
                       checksum_offset => (1 bsl ?ERX_F2FS_LOG_BLOCK_SIZE) - 4,
                       nat_version_bitmap => NatBitmap, sit_version_bitmap => SitBitmap}).

%% The header as a mount reads it, its CRC included.
decode_header(#{cp_payload := Payload} = Super, [Header | Rest]) ->
    erx_f2fs_codec:checkpoint(Super, Header, lists:sublist(Rest, Payload)).

other_pack(#{cp_blkaddr := First}, First) -> First + ?BLOCKS_PER_SEG;
other_pack(#{cp_blkaddr := First}, _Pack) -> First.

%% A log array's first three entries replaced, the rest kept ([F 21]).
over(New, Old) -> New ++ lists:nthtail(length(New), Old).

flip(Bitmap, Indices) ->
    lists:foldl(fun(Index, Bits) ->
                        <<Before:Index/bitstring, Bit:1, After/bitstring>> = Bits,
                        <<Before/bitstring, (1 - Bit):1, After/bitstring>>
                end, Bitmap, Indices).

group(Key, List) ->
    maps:to_list(maps:groups_from_list(Key, List)).

replace(List, Index, Value) ->
    {Before, [_ | After]} = lists:split(Index, List),
    Before ++ [Value | After].

result({ok, Value}) -> Value;
result({need, Addresses}) -> throw({?MODULE, need, Addresses});
result({error, Failure}) -> fail(Failure).

decoded({ok, Value}) -> Value;
decoded({error, Failure}) -> fail(Failure).

-spec fail(erx_f2fs_core:failure()) -> no_return().
fail(Failure) -> throw({?MODULE, failure, Failure}).
