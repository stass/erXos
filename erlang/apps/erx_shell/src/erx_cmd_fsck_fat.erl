%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_fsck_fat).
-moduledoc """
`fsck_fat [-n | -y] file ...`: checks and repairs the FAT volume in each file
(docs/design-fsck-fat.md, "The surface"), a drive volume's raw sectors,
`/media/raw/diskN/sN.data`, or any file of 512-byte sectors holding a FAT
volume, as FreeBSD 15.1's `fsck_msdosfs` checks a device or an image.

* **The check.** erx_fat_check:check/2 over the file's sectors answers every
  finding and the whole repair, or a fatal finding or a refusal, and reads
  nothing it writes. The command prints the findings, numbered, each in
  FreeBSD's sentence through the field escape, since paths and names are the
  medium's bytes.
* **The repair.** `-n` opens the file for reading only and writes nothing; `-y`
  writes the repair without asking; with neither the command asks once, `Apply N
  repairs to PATH? [yn] `, and only a line `y` or `Y` writes. Before the first
  write it flushes the file once, and a flush that fails writes nothing. The
  repair is erx_fat_check:write/4's, step by step, each step flushed.
* **The status.** 0 when nothing the run found is left, 8 when something is: a
  repair not made, a lost chain kept, a fatal finding, a refusal, or a read,
  write or flush that failed; the status of several files is the largest. A
  usage error is `usage`, as for every Erlang command.
* **The medium** is a map of a read, a write and a flush function and the
  file's length in sectors, the command's one route to the bytes, built from
  the opened file by medium/1; medium_checked/4 takes it, so a test hands it a
  fake.

When the file is a drive's `sN.data` and a `-n` run reads it while the drive's
`status` shows `sN_mount rw`, the first line says `mounted rw`: a batch of the
FAT server can change the volume beneath the reads.
""".

-behaviour(erx_cmd).
-erx_command(fsck_fat).
-erx_usage("fsck_fat [-n | -y] file ...").
-erx_heap(16).

-export([run/2]).
-export([run/3, mode/1, exited/1, checked/4, medium_checked/4, volume/2, raw_path/3, drive_status/3]).

-include_lib("kernel/include/file.hrl").

-define(SECTOR, 512).
-define(FSCK_FAILED, 8).

%% What the run may do: write nothing, write without asking, or ask once.
-type mode() :: n | y | ask.
%% The medium a check reads and a repair writes: sectors by index, a flush, and the
%% volume file's length in sectors.
-type medium() :: #{read := fun((non_neg_integer()) -> {ok, binary()} | {error, term()}), write := fun((non_neg_integer(), binary()) -> ok | {error, term()}),
                    flush := fun(() -> ok | {error, term()}), sectors := non_neg_integer()}.
-export_type([mode/0]).

run(Args, Ctx) -> run(Args, Ctx, <<"/media">>).

-doc """
run/2 with Media in place of `/media`, where the drives' trees and their raw
sectors, Media/raw, lie; the host tests hand it a scratch directory.
""".
-spec run([binary()], erx_cmd:ctx(), binary()) -> ok | {error, usage | {reported, binary()}}.
run(Args, Ctx, Media) ->
    case options(Args) of
        {ok, Mode, [_ | _] = Files} ->
            exited(lists:max([checked(Mode, File, Ctx, Media) || File <- Files]));
        _ -> {error, usage}
    end.

options(Args) ->
    case erx_cmd:getopt(Args, "ny") of
        {ok, Flags, Files} ->
            case mode(Flags) of
                {ok, Mode} -> {ok, Mode, Files};
                {error, usage} -> {error, usage}
            end;
        {error, usage} -> {error, usage}
    end.

-doc "The mode of getopt's flags: -n, -y or neither; -n with -y is a usage error.".
-spec mode([char() | {char(), binary()}]) -> {ok, mode()} | {error, usage}.
mode(Flags) ->
    case {lists:member($n, Flags), lists:member($y, Flags)} of
        {true, true} -> {error, usage};
        {true, false} -> {ok, n};
        {false, true} -> {ok, y};
        {false, false} -> {ok, ask}
    end.

-doc "A run's result from the largest status of its files: `ok` for 0.".
-spec exited(0 | 8) -> ok | {error, {reported, binary()}}.
exited(0) -> ok;
exited(Status) -> {error, {reported, integer_to_binary(Status)}}.

-doc """
The status of checking File, as typed, in Mode: the file opened for reading alone
under `-n` and for reading and writing otherwise, and closed when the check ends,
so the last close returns a drive's volume to service. Diagnostics name the
command of Ctx; `fsck` hands its volumes here under fsck_fat's name.
""".
-spec checked(mode(), binary(), erx_cmd:ctx(), binary()) -> 0 | 8.
checked(Mode, File, Ctx, Media) ->
    Path = erx_cmd:path(Ctx, File),
    case code:ensure_loaded(erx_fat_check) =:= {module, erx_fat_check} andalso file:read_file_info(Path) of
        false -> failed(Ctx, File, <<"no FAT checker in this release">>);
        {ok, #file_info{type = directory}} -> failed(Ctx, File, directory_text(Path, Media));
        {ok, #file_info{size = Size}} -> opened(Mode, File, Path, Size, Ctx, Media);
        {error, Why} -> failed(Ctx, File, erx_cmd:format_error(Why))
    end.

%% A directory, with where the raw sectors of a drive's volume are.
directory_text(Path, Media) ->
    case volume(Path, Media) of
        {ok, Disk, Slot} -> [<<"a directory; the volume's sectors are ">>, raw_path(Media, Disk, Slot)];
        error -> <<"a directory">>
    end.

opened(Mode, File, Path, Size, Ctx, Media) ->
    Access = case Mode of n -> [read]; _ -> [read, write] end,
    case file:open(Path, [raw, binary | Access]) of
        {ok, Fd} ->
            try medium_checked(Mode, shown_name(Mode, File, Path, Media), (medium(Fd))#{sectors := Size div ?SECTOR}, Ctx)
            after file:close(Fd)
            end;
        {error, Why} -> failed(Ctx, File, erx_cmd:format_error(Why))
    end.

%% The name the report shows for the file: as typed, and for a drive's volume read
%% under -n while it is mounted rw, with that said.
shown_name(n, File, Path, Media) ->
    case raw_volume(Path, Media) of
        {ok, Disk, Slot} ->
            case drive_status(Media, Disk, <<"s", Slot/binary, "_mount">>) of
                {ok, <<"rw">>} -> {File, <<", mounted rw">>};
                _ -> {File, <<>>}
            end;
        error -> {File, <<>>}
    end;
shown_name(_Mode, File, _Path, _Media) ->
    {File, <<>>}.

-doc "The medium of an opened file, its length in sectors left for the caller.".
-spec medium(file:io_device()) -> medium().
medium(Fd) ->
    #{read => fun(Sector) ->
                      case file:pread(Fd, Sector * ?SECTOR, ?SECTOR) of
                          {ok, <<_:?SECTOR/binary>> = Bytes} -> {ok, Bytes};
                          {ok, _Short} -> {error, eof};
                          eof -> {error, eof};
                          {error, _} = Error -> Error
                      end
              end,
      write => fun(Sector, Bytes) -> file:pwrite(Fd, Sector * ?SECTOR, Bytes) end,
      flush => fun() -> file:sync(Fd) end,
      sectors => 0}.

-doc """
The status of checking the volume on Medium in Mode, its report written to Ctx's
standard output under Name, the file as typed or `{File, Note}` with a note for
the report's first line, and its failures to standard error.
""".
-spec medium_checked(mode(), binary() | {binary(), binary()}, medium(), erx_cmd:ctx()) -> 0 | 8.
medium_checked(Mode, Name, Medium, Ctx) when is_binary(Name) ->
    medium_checked(Mode, {Name, <<>>}, Medium, Ctx);
medium_checked(Mode, {File, Note}, Medium = #{read := Read, sectors := Sectors}, Ctx) ->
    case erx_fat_check:check(Read, Sectors) of
        {ok, Findings, Repair} ->
            erx_cmd:write(Ctx, [escape(File), <<": ">>, kind(Read, Findings, Repair), Note, $\n]),
            reported(Mode, File, Findings, Repair, Medium, Ctx);
        {fatal, Fatal} -> failed(Ctx, File, escape(erx_fat_check:message(Fatal)));
        {refused, Refusal} -> failed(Ctx, File, refusal_text(Refusal))
    end.

%% The report's first line: the volume's FAT type, and the copies that differ and
%% the dirty flag when they are findings.
kind(Read, Findings, Repair) ->
    [fat_type(Read), differing(length([K || {fat_copy_differs, K} <- Findings]), Repair),
     case lists:member(dirty, Findings) of
         true -> <<", dirty">>;
         false -> <<>>
     end].

%% The type the boot sector the check admitted gives; read again, so a sector that
%% changed or stopped reading since, under -n on a mounted volume or a pulled
%% stick, shows as plain FAT.
fat_type(Read) ->
    case Read(0) of
        {ok, Boot} ->
            case erx_fat_read:boot_sector(Boot) of
                {fat, Type} when Type =:= 16; Type =:= 32 -> [<<"FAT">>, integer_to_binary(Type)];
                _ -> <<"FAT">>
            end;
        {error, _} -> <<"FAT">>
    end.

differing(0, _Repair) -> <<>>;
differing(1, #{layout := #{fats := Fats}}) -> io_lib:format(", 1 FAT copy of ~b differs", [Fats]);
differing(Differ, #{layout := #{fats := Fats}}) -> io_lib:format(", ~b FAT copies of ~b differ", [Differ, Fats]).

reported(_Mode, _File, [], none, _Medium, Ctx) ->
    erx_cmd:write(Ctx, <<"nothing to repair\n">>),
    0;
reported(Mode, File, Findings, Repair, Medium, Ctx) ->
    lists:foreach(fun({Index, Finding}) ->
                          erx_cmd:write(Ctx, [integer_to_binary(Index), <<". ">>,
                                              escape(erx_fat_check:message(Finding)), $\n])
                  end, lists:enumerate(Findings)),
    Kept = [Fate || {lost_chain, _, _, Fate} <- Findings, Fate =/= named],
    case length(Findings) - length(Kept) of
        0 -> kept(Kept, Ctx);
        Repairs -> decided(Mode, File, Repairs, Kept, Repair, Medium, Ctx)
    end.

decided(n, _File, Repairs, _Kept, _Repair, _Medium, Ctx) ->
    erx_cmd:write(Ctx, [repairs(Repairs), <<" needed; fsck_fat -y applies them\n">>]),
    ?FSCK_FAILED;
decided(y, File, Repairs, Kept, Repair, Medium, Ctx) ->
    written(File, Repairs, Kept, Repair, Medium, Ctx);
decided(ask, File, Repairs, Kept, Repair, Medium, Ctx) ->
    erx_cmd:write(Ctx, [<<"Apply ">>, repairs(Repairs), <<" to ">>, escape(File), <<"? [yn] ">>]),
    case erx_cmd:read_line(Ctx) of
        Yes when Yes =:= <<"y\n">>; Yes =:= <<"Y\n">>; Yes =:= <<"y">>; Yes =:= <<"Y">> ->
            written(File, Repairs, Kept, Repair, Medium, Ctx);
        _ ->
            erx_cmd:write(Ctx, <<"nothing written\n">>),
            ?FSCK_FAILED
    end.

%% The repair written after one flush that must succeed, so nothing is written on a
%% medium that cannot order its writes.
written(File, Repairs, Kept, Repair, #{read := Read, write := Write, flush := Flush}, Ctx) ->
    case Flush() of
        ok ->
            case erx_fat_check:write(Repair, Read, Write, Flush) of
                ok ->
                    erx_cmd:write(Ctx, [repairs(Repairs), <<" written">>]),
                    case Kept of
                        [] -> erx_cmd:write(Ctx, <<"; nothing left to repair\n">>), 0;
                        _ -> erx_cmd:write(Ctx, <<"\n">>), kept(Kept, Ctx)
                    end;
                {error, Why} ->
                    failed(Ctx, File, [<<"write failed: ">>, cause(Why), <<"; run again">>])
            end;
        {error, Why} ->
            failed(Ctx, File, [<<"cannot flush (">>, cause(Why), <<"); nothing written">>])
    end.

%% Lost chains kept unnamed, by their fates: the volume is writable, and what lets
%% a second run name them is said for each fate that allows it.
kept(Kept, Ctx) ->
    Count = length(Kept),
    Fates = lists:usort(Kept),
    Advice = [advice(Fate) || Fate <- Fates, Fate =/= too_large],
    erx_cmd:write(Ctx, [integer_to_binary(Count), <<" lost chain">>, plural(Count), <<" kept; the volume is writable">>,
                        case Advice of
                            [] -> <<>>;
                            _ -> [<<"; to name ">>, case Count of 1 -> <<"it">>; _ -> <<"them">> end, <<", ">>,
                                  lists:join(<<" and ">>, Advice), <<", then run fsck_fat again">>]
                        end,
                        case lists:member(too_large, Fates) of
                            true -> <<"; a chain over 4 GiB cannot be named">>;
                            false -> <<>>
                        end, $\n]),
    ?FSCK_FAILED.

advice(no_lost_dir) -> <<"make /LOST.DIR">>;
advice(no_slot) -> <<"free a slot in /LOST.DIR">>;
advice(name_taken) -> <<"rename the /LOST.DIR files the findings name">>.

repairs(N) -> [integer_to_binary(N), <<" repair">>, plural(N)].

plural(1) -> <<>>;
plural(_) -> <<"s">>.

%% The text of a refusal of erx_fat_check's; no medium byte reaches it.
refusal_text(fat12) -> <<"FAT12 volumes are not checked">>;
refusal_text(sector_size) -> <<"sectors other than 512 bytes are not checked">>;
refusal_text(not_mirrored) -> <<"the FATs are not mirrored">>;
refusal_text({bound, What}) -> [<<"more ">>, atom_to_binary(What), <<" than the checker holds">>];
refusal_text({read_failed, Sector}) -> [<<"read failed: sector ">>, integer_to_binary(Sector)];
refusal_text({not_writable, Why}) ->
    [<<"the repair would leave the volume read-only (">>, not_writable(Why), <<"); nothing written">>].

not_writable(too_large) -> <<"too large">>;
not_writable(tree) -> <<"tree">>;
not_writable(read_failed) -> <<"read failed">>.

cause(Why) -> escape(erx_cmd:format_error(Why)).

failed(Ctx, File, Text) ->
    erx_cmd:report(Ctx, escape(File), iolist_to_binary(Text)),
    ?FSCK_FAILED.

escape(Text) -> erx_text:escape_field(iolist_to_binary(Text)).

%%% Where a drive's volume lies

-doc """
The drive and volume number of Path when it names a drive's volume, Media/diskN/sN,
as `{ok, <<"N">>, <<"N">>}`, or `error`.
""".
-spec volume(binary(), binary()) -> {ok, binary(), binary()} | error.
volume(Path, Media) ->
    case under(Path, Media) of
        {ok, [<<"disk", Disk/binary>>, <<"s", Slot/binary>>]} -> numbered(Disk, Slot);
        _ -> error
    end.

%% The same for a drive volume's raw file, Media/raw/diskN/sN.data.
raw_volume(Path, Media) ->
    case under(Path, Media) of
        {ok, [<<"raw">>, <<"disk", Disk/binary>>, File]} ->
            case binary:split(File, <<".">>) of
                [<<"s", Slot/binary>>, <<"data">>] -> numbered(Disk, Slot);
                _ -> error
            end;
        _ -> error
    end.

under(Path, Media) ->
    Size = byte_size(Media),
    case Path of
        <<Media:Size/binary, "/", Rest/binary>> -> {ok, binary:split(Rest, <<"/">>, [global])};
        _ -> error
    end.

numbered(Disk, Slot) ->
    case number(Disk) andalso number(Slot) of
        true -> {ok, Disk, Slot};
        false -> error
    end.

number(<<>>) -> false;
number(Digits) -> lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Digits)).

-doc "The raw file of drive Disk's volume Slot under Media: Media/raw/diskN/sN.data.".
-spec raw_path(binary(), binary(), binary()) -> binary().
raw_path(Media, Disk, Slot) -> <<Media/binary, "/raw/disk", Disk/binary, "/s", Slot/binary, ".data">>.

-doc """
The value of Name on drive Disk's `status` under Media, one `NAME <tab> VALUE`
line each, the value as the field escape wrote it; `error` when the file does not
read or holds no such line.
""".
-spec drive_status(binary(), binary(), binary()) -> {ok, binary()} | error.
drive_status(Media, Disk, Name) ->
    case file:read_file(<<Media/binary, "/disk", Disk/binary, "/status">>) of
        {ok, Text} ->
            case [Value || Line <- binary:split(Text, <<"\n">>, [global]), [Key, Value] <- [binary:split(Line, <<"\t">>)],
                           Key =:= Name] of
                [Value | _] -> {ok, Value};
                [] -> error
            end;
        {error, _} -> error
    end.
