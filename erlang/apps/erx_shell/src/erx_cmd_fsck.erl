%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_fsck).
-moduledoc """
`fsck [-n | -y] [-t fat] volume ...` (docs/design-fsck-fat.md, "`fsck`"): checks
each volume named as a user knows it, `/media/diskN/sN`, with the checker of its
format, as FreeBSD 15.1's `fsck(8)` runs `fsck_TYPE` on a device. FAT's checker is
fsck_fat's, run on the volume's raw sectors, `/media/raw/diskN/sN.data`, with the
same flag, its diagnostics under fsck_fat's name.

The format is `-t`'s when given, and otherwise the drive's `status` line `sN`,
never the volume's own bytes, so a volume the probe named another format never
reaches FAT's checker. A format with no checker, a format the probe did not know
and no `-t`, a path that is not a drive's volume, and a session with no raw
sectors of the drive, which holds no `media_raw` grant, each fail that volume
with status 8. erXos has no fstab, so `fsck` with no volume refuses. The status is
the largest of the volumes'; a usage error is `usage`, as for every Erlang
command.
""".

-behaviour(erx_cmd).
-erx_command(fsck).
-erx_usage("fsck [-n | -y] [-t fat] volume ...").
-erx_heap(16).

-export([run/2]).
-export([run/3]).

-include_lib("kernel/include/file.hrl").

-define(FSCK_FAILED, 8).

run(Args, Ctx) -> run(Args, Ctx, <<"/media">>).

-doc "run/2 with Media in place of `/media`; the host tests hand it a scratch directory.".
-spec run([binary()], erx_cmd:ctx(), binary()) -> ok | {error, usage | {reported, binary()}}.
run(Args, Ctx, Media) ->
    case options(Args) of
        {ok, _Mode, _Type, []} ->
            erx_cmd:say(Ctx, <<"fsck: name a volume\n">>),
            exited(?FSCK_FAILED);
        {ok, Mode, Type, Volumes} ->
            exited(lists:max([checked(Mode, Type, Volume, Ctx, Media) || Volume <- Volumes]));
        {error, usage} -> {error, usage}
    end.

%% -n or -y or neither, and -t's format, the status's when absent.
options(Args) ->
    case erx_cmd:getopt(Args, "nyt:") of
        {ok, Flags, Volumes} ->
            Type = lists:foldl(fun({$t, Name}, _) -> {given, Name}; (_, Acc) -> Acc end, status, Flags),
            case {lists:member($n, Flags), lists:member($y, Flags)} of
                {true, true} -> {error, usage};
                {true, false} -> {ok, n, Type, Volumes};
                {false, true} -> {ok, y, Type, Volumes};
                {false, false} -> {ok, ask, Type, Volumes}
            end;
        {error, usage} -> {error, usage}
    end.

exited(0) -> ok;
exited(Status) -> {error, {reported, integer_to_binary(Status)}}.

checked(Mode, Type, Volume, Ctx, Media) ->
    Path = erx_cmd:path(Ctx, Volume),
    case erx_cmd_fsck_fat:volume(Path, Media) of
        {ok, Disk, Slot} ->
            Raw = <<Media/binary, "/raw/disk", Disk/binary>>,
            case file:read_file_info(Raw) of
                {ok, #file_info{type = directory}} ->
                    case format(Type, Media, Disk, Slot) of
                        {ok, <<"fat">>} ->
                            erx_cmd_fsck_fat:checked(Mode, <<Raw/binary, "/s", Slot/binary, ".data">>,
                                                     Ctx#{name := <<"fsck_fat">>}, Media);
                        {ok, Name} -> failed(Ctx, Path, [<<"no checker for ">>, Name, <<" volumes">>]);
                        unknown -> failed(Ctx, Path, <<"unknown format; give -t">>)
                    end;
                _ -> failed(Ctx, Path, <<"no raw sectors in this session">>)
            end;
        error -> failed(Ctx, Path, <<"not a drive's volume; name it /media/diskN/sN">>)
    end.

%% The volume's format: -t's, or the drive's status line sN, a name of the probe's
%% table, field-escaped; `unknown` when the probe knew none or no line reads.
format({given, Name}, _Media, _Disk, _Slot) -> {ok, erx_text:escape_field(Name)};
format(status, Media, Disk, Slot) ->
    case erx_cmd_fsck_fat:drive_status(Media, Disk, <<"s", Slot/binary>>) of
        {ok, <<"unknown">>} -> unknown;
        {ok, Name} -> {ok, Name};
        error -> unknown
    end.

failed(Ctx, Path, Text) ->
    erx_cmd:report(Ctx, erx_text:escape_field(Path), iolist_to_binary(Text)),
    ?FSCK_FAILED.
