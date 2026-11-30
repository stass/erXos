%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_ls).
-moduledoc """
`ls [-1adl] [file ...]`: FreeBSD's ls (bin/ls) with a small core of its
options (docs/design-shell.md, "Text commands").

It lists a file by the name given and a directory by the names it holds,
the working directory's for no operand, sorted byte by byte, without
those that start with `.` unless `-a` is given. With more than one
operand, files come first, and each directory's names follow an empty
line and a line with its name and `:`. Under `-d` a directory is listed
as a file, by its own name and among the files, as FreeBSD's `-d` lists
it (f_listdir, bin/ls/ls.c).

At a terminal (erx_cmd:isatty/2) it writes the names in columns across
the terminal's width (erx_cmd:columns/1, 80 when unknown), sorted down
the columns and separated by tabs, as FreeBSD's printcol() does
(bin/ls/print.c); elsewhere, or under `-1`, one name a line. `-l` writes
FreeBSD's long format: a `total` line for each directory, then for each
name its mode, link count, owner, group, size, modification time and
name, the time with the hour and minute within six months of now and the
year otherwise, in UTC. Owner and group are numbers, as FreeBSD's `-n`
writes them, since no user database exists. A value the file server does
not report prints `-` in its column: the `total` line's block count,
which `file` does not give, and an owner or group the file server keeps
none of.

A name is written through the line escape at a terminal and as its bytes
elsewhere, as FreeBSD's writes `?` for a character that does not print
at a terminal only (bin/ls/ls.c). Status, as FreeBSD's: 1 when an
operand or a directory could not be read, each reported as `ls: name:
reason`.
""".

-behaviour(erx_cmd).
-erx_command(ls).
-erx_usage("ls [-1adl] [file ...]").

-export([run/2]).
-export([columns/2, long/2]).

-include_lib("kernel/include/file.hrl").

-define(TAB, 8).
-define(SIX_MONTHS, (182 * 86400)).

run(Args, Ctx) ->
    case erx_cmd:getopt(Args, "1adl") of
        {ok, Flags, Operands} ->
            Tty = erx_cmd:isatty(Ctx, stdout),
            Across = Tty andalso not lists:member($1, Flags) andalso not lists:member($l, Flags),
            Options = #{all => lists:member($a, Flags), long => lists:member($l, Flags),
                        as_files => lists:member($d, Flags),
                        across => Across, tty => Tty,
                        width => width(Ctx, Across),
                        now => os:system_time(second)},
            list(case Operands of [] -> [<<".">>]; _ -> Operands end, Options, Ctx);
        {error, usage} ->
            {error, usage}
    end.

%% The width matters only to a listing in columns, which -1 and -l are not.
width(Ctx, true) -> case erx_cmd:columns(Ctx) of unknown -> 80; Width -> Width end;
width(_Ctx, false) -> 80.

list(Operands, Options, Ctx) ->
    Infos = [{Name, file:read_link_info(erx_cmd:path(Ctx, Name), [{time, posix}])} || Name <- Operands],
    Missing = [report(Ctx, Name, Reason) || {Name, {error, Reason}} <- Infos],
    AsFiles = maps:get(as_files, Options),
    Files = lists:sort([{Name, Info} || {Name, {ok, #file_info{type = Type} = Info}} <- Infos,
                                        AsFiles orelse Type =/= directory]),
    Dirs = lists:sort([Name || not AsFiles, {Name, {ok, #file_info{type = directory}}} <- Infos]),
    FileInfo = maps:from_list(Files),
    Files =/= [] andalso print([Name || {Name, _} <- Files], fun(Name) -> map_get(Name, FileInfo) end,
                               false, Options, Ctx),
    Headed = length(Operands) > 1,
    Unread = [Dir || {Index, Dir} <- lists:enumerate(Dirs),
                     directory(Dir, Headed, Index =:= 1 andalso Files =:= [], Options, Ctx) =:= error],
    case Missing ++ Unread of
        [] -> ok;
        _ -> {error, {reported, <<"1">>}}
    end.

report(Ctx, Name, Reason) ->
    erx_cmd:say(Ctx, [<<"ls: ">>, Name, <<": ">>, erx_cmd:format_error(Reason), $\n]),
    Name.

%% A directory's names, after its heading when there are several operands,
%% the first heading with no empty line before it.
directory(Dir, Headed, First, Options, Ctx) ->
    Path = erx_cmd:path(Ctx, Dir),
    case file:list_dir(Path) of
        {ok, Raw} ->
            Headed andalso erx_cmd:write(Ctx, [[$\n || not First], shown(Dir, Options), <<":\n">>]),
            Names = lists:sort([Name || Name <- lists:map(fun binary_name/1, Raw),
                                        maps:get(all, Options) orelse binary:first(Name) =/= $.]),
            print(Names, fun(Name) -> info(erx_cmd:path(Path, Name)) end, true, Options, Ctx),
            ok;
        {error, Reason} ->
            report(Ctx, Dir, Reason),
            error
    end.

info(Path) ->
    case file:read_link_info(Path, [{time, posix}]) of
        {ok, Info} -> Info;
        {error, _} -> unknown
    end.

%% Names in the format Options choose. Only the long format shows a name's
%% attributes, so only it asks InfoOf for them: the short formats list
%% names alone, as FreeBSD's ls asks fts for names alone without -l
%% (FTS_NAMEONLY, bin/ls/ls.c:539-550 and 663-668), and a directory's
%% listing reads nothing of its entries, each of which under /proc would
%% be an inspector query.
print(Names, InfoOf, InDirectory, #{long := true} = Options, Ctx) ->
    erx_cmd:write(Ctx, [[<<"total -\n">> || InDirectory],
                        long([{shown(Name, Options), InfoOf(Name)} || Name <- Names], Options)]);
print(Names, _InfoOf, _InDirectory, #{across := true, width := Width} = Options, Ctx) ->
    erx_cmd:write(Ctx, columns([shown(Name, Options) || Name <- Names], Width));
print(Names, _InfoOf, _InDirectory, Options, Ctx) ->
    erx_cmd:write(Ctx, [[shown(Name, Options), $\n] || Name <- Names]).

%% A name as it is written: escaped at a terminal, its bytes elsewhere.
shown(Name, #{tty := true}) -> erx_text:escape_line(Name);
shown(Name, #{tty := false}) -> Name.

binary_name(Name) when is_binary(Name) -> Name;
binary_name(Name) -> unicode:characters_to_binary(Name).

%%% The pure layouts

-doc """
Names, each already escaped for the terminal, in columns across Width,
sorted down the columns, as FreeBSD's printcol(): each column is as wide
as the longest name rounded up past the next tab stop, and a row reaches
the next column with tabs; when two columns do not fit, one name a line.
""".
-spec columns([binary()], pos_integer()) -> iodata().
columns([], _Width) ->
    [];
columns(Names, Width) ->
    Max = lists:max([string:length(Name) || Name <- Names]),
    ColWidth = (Max div ?TAB + 1) * ?TAB,
    case Width < 2 * ColWidth of
        true ->
            [[Name, $\n] || Name <- Names];
        false ->
            Count = length(Names),
            NumCols = Width div ColWidth,
            NumRows = (Count + NumCols - 1) div NumCols,
            Array = list_to_tuple(Names),
            [row([element(Base + 1, Array) || Base <- lists:seq(Row, Count - 1, NumRows)], ColWidth)
             || Row <- lists:seq(0, NumRows - 1)]
    end.

%% A row's names, each but the last followed by tabs to its column's end.
row(Names, ColWidth) ->
    {Text, _} = lists:foldl(fun(Name, {Acc, Col}) ->
                                    Chars = string:length(Name),
                                    {[Acc, Name, tabs(Col * ColWidth + Chars, (Col + 1) * ColWidth)], Col + 1}
                            end, {[], 0}, lists:droplast(Names)),
    [Text, lists:last(Names), $\n].

%% The tabs from column At to the last tab stop at or before End.
tabs(At, End) ->
    Next = (At div ?TAB + 1) * ?TAB,
    case Next =< End of
        true -> [$\t | tabs(Next, End)];
        false -> []
    end.

-doc """
Names and their file information in FreeBSD's long format, printlong()'s
columns: mode, link count, owner, group, size, time and name, with `-`
for what the file server did not report.
""".
-spec long([{binary(), #file_info{} | unknown}], #{now := integer(), _ => _}) -> iodata().
long([], _Options) ->
    [];
long(Entries, #{now := Now}) ->
    Rows = [fields(Info, Now) ++ [Name] || {Name, Info} <- Entries],
    [Links, Owner, Group, Size] = [lists:max([string:length(lists:nth(I, Row)) || Row <- Rows])
                                   || I <- [2, 3, 4, 5]],
    [[Mode, $\s, pad(right, L, Links), $\s, pad(left, U, Owner), $\s, pad(left, G, Group), $\s,
      pad(right, S, Size), $\s, Time, $\s, Name, $\n]
     || [Mode, L, U, G, S, Time, Name] <- Rows].

fields(unknown, _Now) ->
    [<<"?--------- ">>, <<"-">>, <<"-">>, <<"-">>, <<"-">>, <<"-">>];
fields(#file_info{} = Info, Now) ->
    [mode(Info), number(Info#file_info.links), number(Info#file_info.uid),
     number(Info#file_info.gid), number(Info#file_info.size), time(Info#file_info.mtime, Now)].

number(N) when is_integer(N), N >= 0 -> integer_to_binary(N);
number(_Missing) -> <<"-">>.

pad(left, Text, Width) -> [Text, binary:copy(<<" ">>, max(0, Width - string:length(Text)))];
pad(right, Text, Width) -> [binary:copy(<<" ">>, max(0, Width - string:length(Text))), Text].

%% strmode(3): the type, three triplets with the set-id and sticky bits,
%% and a space where FreeBSD marks an ACL.
mode(#file_info{type = Type, mode = Mode}) when is_integer(Mode) ->
    Bit = fun(Mask, Char) -> case Mode band Mask of 0 -> $-; _ -> Char end end,
    Special = fun(Exec, Set, Lower, Upper) ->
                      case {Mode band Exec =/= 0, Mode band Set =/= 0} of
                          {true, true} -> Lower;
                          {false, true} -> Upper;
                          {true, false} -> $x;
                          {false, false} -> $-
                      end
              end,
    <<(type_char(Type)), (Bit(8#400, $r)), (Bit(8#200, $w)), (Special(8#100, 8#4000, $s, $S)),
      (Bit(8#40, $r)), (Bit(8#20, $w)), (Special(8#10, 8#2000, $s, $S)),
      (Bit(8#4, $r)), (Bit(8#2, $w)), (Special(8#1, 8#1000, $t, $T)), $\s>>;
mode(#file_info{type = Type}) ->
    <<(type_char(Type)), "--------- ">>.

type_char(directory) -> $d;
type_char(regular) -> $-;
type_char(symlink) -> $l;
type_char(device) -> $c;
type_char(_Other) -> $?.

%% `%b %e %R` within six months of now, `%b %e  %Y` otherwise, by date(1)'s strftime.
time(Seconds, Now) when is_integer(Seconds) ->
    Format = case Seconds + ?SIX_MONTHS > Now andalso Seconds < Now + ?SIX_MONTHS of
                 true -> <<"%b %e %R">>;
                 false -> <<"%b %e  %Y">>
             end,
    erx_cmd_date:format(Format, Seconds * 1000000000);
time(_Missing, _Now) ->
    <<"-">>.
