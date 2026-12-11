%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_less).
-moduledoc """
`less [file]`: a pager, the common path of FreeBSD's less(1)
(docs/design-shell.md, "Text commands").

On a screen, where standard output is the terminal, `less` shows the
file one window at a time, the terminal's height less the prompt's line,
and takes keys in the line discipline's non-canonical mode: Space, `f`
or Page Down a window forward, `b` or Page Up a window back, `j`, Return
or the down arrow a row forward, `k` or the up arrow a row back, `g` the
top, `G` the end, `/pattern` a search forward from the first line shown,
`n` the next match after it and `N` the one before it, and `q` quits.
Each other key does nothing. The prompt is less's default: the file's
name on the first prompt, `(END)` once the window shows the end, else
`:`. Long lines fold at the terminal's width; past the end of the file a
row shows `~`.

A file's bytes are shown in less's own notation, never raw: a C0 control
and DEL in caret notation, `^[` for Escape, a tab as spaces to the next
multiple of 8, every other unsafe code point of the line escape's table
(erx_text:unsafe/1) as `<U+0085>`, and each byte that is not valid UTF-8
as `<9B>`, the caret and byte tokens in standout; a carriage return
before a newline is dropped. So no escape sequence of a file reaches the
terminal. Each character takes one column. A pattern is an extended
regular expression, as `grep -E` reads it (erx_grep_re), matched against
a line's bytes under `grep`'s match limit. A file of more than 16 MiB is
refused.

Where standard input is not the terminal, as in `ls | less`, `less` reads
its input there and opens the session's terminal for keys
(erx_cmd:open_tty/1), as less reads them from /dev/tty; standard input
has no name on the prompt. Where the session has no terminal to open,
`less` writes its input whole in the same notation, unpaged. Where
standard output is not the terminal, it writes its input as `cat` does,
as FreeBSD's less does.

The decisions are pure: lines/1 indexes a file's lines, new/3 makes a
pager over them, input/2 takes the bytes typed and says whether to quit,
resize/2 takes a new size and screen/1 draws a whole screen. run/2 reads
the input, sets and restores the terminal and moves bytes between them.
""".

-behaviour(erx_cmd).
-erx_command(less).
-erx_usage("less [file]").

-export([run/2]).
-export([new/3, input/2, resize/2, screen/1, lines/1, line/2, line_count/1, rows/2, notation/1]).

-export_type([pager/0, size/0, lines/0]).

%% The terminal's height and width.
-type size() :: {Rows :: pos_integer(), Columns :: pos_integer()}.

%% A file's bytes and where each of its lines starts, so a line is a part
%% of the bytes and the index costs a word a line.
-opaque lines() :: {binary(), tuple()}.

%% A place in the file: a line, from 1, and a row of that line's folding,
%% from 0. {Count + 1, 0} is past the last line.
-type place() :: {pos_integer(), non_neg_integer()}.

%% What the keys typed are doing: paging, or typing a search pattern.
-type mode() :: paging | {search, binary()}.

%% The pager: the file's lines, the name its prompt shows, the screen's
%% size, the first row shown, the mode, a message the prompt's line shows
%% until the next key, whether the prompt has been shown, the last search's
%% pattern, as typed, and the bytes of a key sequence not yet complete.
-opaque pager() :: #{lines := lines(), name := binary() | none, size := size(), top := place(),
                     mode := mode(), message := binary() | none, first := boolean(),
                     pattern := none | binary(), pending := binary()}.

%% Tabs stop every 8 columns, as less's default -x.
-define(TAB, 8).
%% The longest search pattern, as erx_grep_re's.
-define(MAX_PATTERN, 4096).
%% A key sequence longer than this is not one the terminals send.
-define(MAX_SEQUENCE, 16).
%% grep's limits on one match (erx_cmd_grep).
-define(MATCH_LIMIT, 1000000).
-define(RECURSION_LIMIT, 10000).
%% The size when the terminal tells none.
-define(DEFAULT_SIZE, {24, 80}).
%% The most input less holds: the file and its index stay well inside the
%% command's heap limit (docs/design-shell.md, SH2).
-define(MAX_INPUT, 16 bsl 20).

-define(HOME_CLEAR, <<"\e[H\e[2J">>).
-define(STANDOUT, <<"\e[7m">>).
-define(STANDOUT_END, <<"\e[27m">>).

%%% The command

-spec run([binary()], erx_cmd:ctx()) -> ok | {error, term()}.
run(Args, Ctx) ->
    case erx_cmd:getopt(Args, "") of
        {ok, [], Files} when length(Files) =< 1 ->
            case erx_cmd:isatty(Ctx, stdout) of
                true -> on_screen(Files, Ctx);
                false -> erx_cmd_cat:run(Files, Ctx)
            end;
        _ ->
            {error, usage}
    end.

%% Keys come from the terminal that is standard input, else from the
%% session's terminal less opens, as less reads them from /dev/tty, and the
%% input from the file or standard input. With no terminal to open, there
%% are no keys to page with.
on_screen(Files, Ctx) ->
    case {erx_cmd:tty(Ctx, tcgetattr), Files} of
        %% The terminal that is standard input gives keys, not text.
        {{ok, _}, []} -> {error, usage};
        {{ok, Cooked}, [File]} -> page(File, Cooked, Ctx, Ctx);
        {{error, enotty}, _} ->
            case erx_cmd:open_tty(Ctx) of
                {ok, Keys} ->
                    %% The relay answers tcgetattr to every holder, a
                    %% background job's too, as FreeBSD's terminal does.
                    {ok, Cooked} = erx_cmd:tty(Keys, tcgetattr),
                    page(input_name(Files), Cooked, Ctx, Keys);
                {error, enxio} ->
                    show(input_name(Files), Ctx)
            end
    end.

%% The input's name: the file, or `-` for standard input.
input_name([File]) -> File;
input_name([]) -> <<"-">>.

%% Pages Name's input, read through Ctx, taking keys and drawing through
%% Keys, whose standard input is the terminal.
page(Name, Cooked, Ctx, Keys) ->
    case read_input(Name, Ctx) of
        {ok, Bytes} ->
            Pager = new(lines(Bytes), prompt_name(Name), screen_size(Keys)),
            ok = erx_cmd:tty(Keys, {tcsetattr, raw(Cooked)}),
            ok = erx_cmd:catch_events([winch]),
            try
                loop(Pager, <<>>, Keys)
            after
                erx_cmd:write(Keys, <<"\r\e[K">>),
                erx_cmd:tty(Keys, {tcsetattr, Cooked})
            end;
        {error, Reason} ->
            erx_cmd:report(Ctx, Name, Reason),
            {error, {reported, Reason}}
    end.

%% Standard input has no name for the prompt, as less's has none.
prompt_name(<<"-">>) -> none;
prompt_name(File) -> File.

%% No keys to take: the input whole, in less's notation.
show(Name, Ctx) ->
    case read_input(Name, Ctx) of
        {ok, Bytes} ->
            Lines = lines(Bytes),
            erx_cmd:write(Ctx, [[notation(line(N, Lines)), $\n] || N <- lists:seq(1, line_count(Lines))]);
        {error, Reason} ->
            erx_cmd:report(Ctx, Name, Reason),
            {error, {reported, Reason}}
    end.

%% The input, at most ?MAX_INPUT bytes of it: a file, or standard input for
%% `-`.
read_input(<<"-">>, Ctx) ->
    read_stdin(Ctx, []);
read_input(File, Ctx) ->
    case file:open(erx_cmd:path(Ctx, File), [read, raw, binary]) of
        {ok, Fd} ->
            try file:read(Fd, ?MAX_INPUT + 1) of
                {ok, Bytes} when byte_size(Bytes) > ?MAX_INPUT -> {error, efbig};
                {ok, Bytes} -> {ok, Bytes};
                eof -> {ok, <<>>};
                {error, Reason} -> {error, Reason}
            after
                file:close(Fd)
            end;
        {error, Reason} ->
            {error, Reason}
    end.

read_stdin(Ctx, Got) ->
    case erx_cmd:read(Ctx) of
        eof -> {ok, iolist_to_binary(lists:reverse(Got))};
        Bytes ->
            case iolist_size(Got) + byte_size(Bytes) > ?MAX_INPUT of
                true -> {error, efbig};
                false -> read_stdin(Ctx, [Bytes | Got])
            end
    end.

%% The line discipline's non-canonical mode, with echo off, each key as it
%% is typed; ISIG stays set, so Ctrl-C ends less as it ends any command,
%% and the terminal's termios ends with the job.
raw(#{lflag := Local, cc := Chars} = Termios) ->
    Termios#{lflag := Local -- [icanon, echo], cc := Chars#{vmin := 1, vtime := 0}}.

%% The size the terminal reports, as less takes the window system's first,
%% else LINES and COLUMNS, else 24 by 80.
screen_size(Ctx) ->
    case erx_cmd:tty(Ctx, winsize) of
        {ok, Size} ->
            Size;
        {error, _} ->
            case {erx_cmd:rows(Ctx), erx_cmd:columns(Ctx)} of
                {Rows, Columns} when is_integer(Rows), is_integer(Columns) -> {Rows, Columns};
                _ -> ?DEFAULT_SIZE
            end
    end.

%% Draws the screen, arms one ready report of the terminal and waits for it.
loop(Pager, Shown, #{stdin := {terminal, Relay}} = Ctx) ->
    Screen = draw(Pager, Shown, Ctx),
    {ok, Open} = erx_cmd:watch(Ctx),
    Gone = monitor(process, Relay),
    wait(Pager, Screen, {Open, Gone}, Ctx).

%% Takes the keys of the armed report, or a change of the terminal's size,
%% after which the report is still to come. The relay's end, with its
%% terminal, ends less as end of file does.
wait(Pager, Shown, {Open, Gone} = Armed, Ctx) ->
    receive
        {'DOWN', Gone, process, _, _} ->
            ok;
        {ready, Open, _, _} = Ready ->
            demonitor(Gone, [flush]),
            case erx_cmd:read(Ctx, Ready) of
                eof ->
                    ok;
                Bytes ->
                    case input(Bytes, Pager) of
                        {quit, _} -> ok;
                        {continue, Next} -> loop(Next, Shown, Ctx)
                    end
            end;
        {erx_cmd, winch} ->
            _ = erx_cmd:requested(winch),
            Resized = case erx_cmd:tty(Ctx, winsize) of
                          {ok, Size} -> resize(Pager, Size);
                          {error, _} -> Pager
                      end,
            wait(Resized, draw(Resized, Shown, Ctx), Armed, Ctx)
    end.

%% Writes the screen when it differs from the one shown, and answers it.
draw(Pager, Shown, Ctx) ->
    Screen = iolist_to_binary(screen(Pager)),
    Screen =:= Shown orelse erx_cmd:write(Ctx, Screen),
    Screen.

%%% Lines

-doc """
A file's lines: each ends before its newline, and before a carriage
return that precedes it. A last line without a newline is a line; an
empty file has none.
""".
-spec lines(binary()) -> lines().
lines(Bytes) ->
    {Bytes, list_to_tuple(starts(Bytes, 0, []))}.

starts(Bytes, From, Starts) when From >= byte_size(Bytes) ->
    lists:reverse(Starts);
starts(Bytes, From, Starts) ->
    case binary:match(Bytes, <<"\n">>, [{scope, {From, byte_size(Bytes) - From}}]) of
        {Newline, 1} -> starts(Bytes, Newline + 1, [From | Starts]);
        nomatch -> lists:reverse([From | Starts])
    end.

-doc "The number of lines.".
-spec line_count(lines()) -> non_neg_integer().
line_count({_Bytes, Starts}) -> tuple_size(Starts).

-doc "Line N, from 1.".
-spec line(pos_integer(), lines()) -> binary().
line(N, {Bytes, Starts}) ->
    Start = element(N, Starts),
    End = case N < tuple_size(Starts) of
              true -> element(N + 1, Starts) - 1;
              false when binary_part(Bytes, byte_size(Bytes), -1) =:= <<"\n">> -> byte_size(Bytes) - 1;
              false -> byte_size(Bytes)
          end,
    chomp_return(binary:part(Bytes, Start, End - Start)).

chomp_return(<<>>) -> <<>>;
chomp_return(Line) ->
    case binary:last(Line) of
        $\r -> binary:part(Line, 0, byte_size(Line) - 1);
        _ -> Line
    end.

%%% The pager

-doc "A pager at the top of Lines, whose first prompt shows Name.".
-spec new(lines(), binary() | none, size()) -> pager().
new(Lines, Name, Size) ->
    #{lines => Lines, name => Name, size => Size, top => {1, 0}, mode => paging,
      message => none, first => true, pattern => none, pending => <<>>}.

-doc "The pager at a new size, at the same line.".
-spec resize(pager(), size()) -> pager().
resize(#{top := {Line, _}} = Pager, Size) ->
    Pager#{size := Size, top := {Line, 0}}.

-doc """
The pager after the bytes typed: `{quit, Pager}` at `q`, which drops any
bytes after it, else `{continue, Pager}`. A control sequence cut between
two reads waits for its next byte; an Escape that ends a read is the
Escape key.
""".
-spec input(binary(), pager()) -> {quit | continue, pager()}.
input(Bytes, #{pending := Pending} = Pager) ->
    {Keys, Rest} = keys(<<Pending/binary, Bytes/binary>>, []),
    keys_into(Keys, Pager#{pending := Rest}).

keys_into([], Pager) ->
    {continue, Pager};
keys_into([Key | Keys], Pager) ->
    case key(Key, Pager#{message := none}) of
        quit -> {quit, Pager};
        Next -> keys_into(Keys, Next#{first := false})
    end.

%% The keys of the bytes typed, and the start of a sequence still cut off.
keys(<<>>, Keys) ->
    {lists:reverse(Keys), <<>>};
keys(<<27, $[, Rest/binary>> = Bytes, Keys) ->
    sequence(Rest, Bytes, Keys, 2);
keys(<<27, $O, Final, Rest/binary>>, Keys) ->
    keys(Rest, [arrow(Final) | Keys]);
keys(<<27, $O>> = Bytes, Keys) ->
    {lists:reverse(Keys), Bytes};
keys(<<27, Rest/binary>>, Keys) ->
    keys(Rest, [escape | Keys]);
keys(<<Byte, Rest/binary>>, Keys) ->
    keys(Rest, [Byte | Keys]).

%% A control sequence, `ESC [`, its parameter bytes and a final byte: the
%% arrows and Page Up and Down are keys; every other one is an unknown key.
sequence(_Rest, Bytes, Keys, Length) when Length > ?MAX_SEQUENCE ->
    <<_:Length/binary, More/binary>> = Bytes,
    keys(More, [unknown | Keys]);
sequence(<<>>, Bytes, Keys, _Length) ->
    {lists:reverse(Keys), Bytes};
sequence(<<Final, Rest/binary>>, Bytes, Keys, Length) when Final >= 16#40, Final =< 16#7e ->
    Body = binary:part(Bytes, 2, Length - 2),
    keys(Rest, [control(Body, Final) | Keys]);
sequence(<<_Parameter, Rest/binary>>, Bytes, Keys, Length) ->
    sequence(Rest, Bytes, Keys, Length + 1).

control(<<>>, Final) -> arrow(Final);
control(<<"5">>, $~) -> page_up;
control(<<"6">>, $~) -> page_down;
control(_Body, _Final) -> unknown.

arrow($A) -> up;
arrow($B) -> down;
arrow(_) -> unknown.

%% One key in a mode.
key(Key, #{mode := paging} = Pager) ->
    act(action(Key), Pager);
key(Key, #{mode := {search, Text}} = Pager) ->
    searching(Key, Text, Pager).

%% What a key does while paging, as less's keys (less(1), "COMMANDS").
action(Key) when Key =:= $\s; Key =:= $f; Key =:= $\^F; Key =:= $\^V; Key =:= page_down -> forward_window;
action(Key) when Key =:= $b; Key =:= $\^B; Key =:= page_up -> back_window;
action(Key) when Key =:= $j; Key =:= $\r; Key =:= $\n; Key =:= $e; Key =:= $\^E; Key =:= $\^N;
                 Key =:= down -> forward_line;
action(Key) when Key =:= $k; Key =:= $y; Key =:= $\^Y; Key =:= $\^P; Key =:= $\^K; Key =:= up -> back_line;
action(Key) when Key =:= $g; Key =:= $< -> first;
action(Key) when Key =:= $G; Key =:= $> -> last;
action($/) -> search;
action($n) -> next;
action($N) -> previous;
action(Key) when Key =:= $q; Key =:= $Q -> quit;
action(_Key) -> nothing.

act(forward_window, Pager) -> forward(window(Pager), Pager);
act(back_window, Pager) -> back(window(Pager), Pager);
act(forward_line, Pager) -> forward(1, Pager);
act(back_line, Pager) -> back(1, Pager);
act(first, Pager) -> Pager#{top := {1, 0}};
act(last, Pager) -> Pager#{top := last_top(Pager)};
act(search, Pager) -> Pager#{mode := {search, <<>>}};
act(next, Pager) -> find(after_top, Pager);
act(previous, Pager) -> find(before_top, Pager);
act(quit, _Pager) -> quit;
act(nothing, Pager) -> Pager.

%% Forward stops where the window shows the file's last row at its bottom,
%% or stays where a search put it below that.
forward(Count, #{top := Top} = Pager) ->
    Pager#{top := max(Top, min(advance(Top, Count, Pager), last_top(Pager)))}.

back(Count, #{top := Top} = Pager) ->
    Pager#{top := retreat(Top, Count, Pager)}.

%% Typing a pattern: Return searches, Backspace or Delete takes a character
%% back and leaves the prompt when there is none, Escape leaves it, and
%% every other byte the terminal sends as text is added.
searching(Key, Text, Pager) when Key =:= $\r; Key =:= $\n ->
    search(Text, Pager#{mode := paging});
searching(Key, <<>>, Pager) when Key =:= $\b; Key =:= 127 ->
    Pager#{mode := paging};
searching(Key, Text, Pager) when Key =:= $\b; Key =:= 127 ->
    Pager#{mode := {search, drop_char(Text)}};
searching(escape, _Text, Pager) ->
    Pager#{mode := paging};
searching(Byte, Text, Pager) when is_integer(Byte), Byte >= $\s, Byte =/= 127,
                                  byte_size(Text) < ?MAX_PATTERN ->
    Pager#{mode := {search, <<Text/binary, Byte>>}};
searching(_Key, _Text, Pager) ->
    Pager.

%% The text less its last character: back to the lead byte of its last
%% UTF-8 sequence when that sequence is whole, else less its last byte.
drop_char(Text) ->
    Size = byte_size(Text),
    Leads = [N || N <- lists:seq(max(0, Size - 4), Size - 1), binary:at(Text, N) band 16#c0 =/= 16#80],
    Start = case Leads of [] -> Size - 1; _ -> lists:last(Leads) end,
    case binary:part(Text, Start, Size - Start) of
        <<_/utf8>> -> binary:part(Text, 0, Start);
        _ -> binary:part(Text, 0, Size - 1)
    end.

%% A new pattern searches from the first line shown; an empty one repeats
%% the last search, as less's does.
search(<<>>, #{pattern := none} = Pager) ->
    Pager;
search(<<>>, Pager) ->
    find(after_top, Pager);
search(Text, Pager) ->
    case compile(Text) of
        {ok, _MP} -> find(from_top, Pager#{pattern := Text});
        {error, Message} -> Pager#{message := Message}
    end.

compile(Text) ->
    case erx_grep_re:translate(Text, ere) of
        {ok, Source} ->
            case re:compile(Source, erx_grep_re:options(#{ignore_case => false})) of
                {ok, MP} -> {ok, MP};
                {error, _} -> {error, <<"Invalid pattern">>}
            end;
        {error, Message} ->
            {error, Message}
    end.

%% The first matching line from the first line shown, after it or before
%% it; the match's line becomes the first shown. The pattern compiled when
%% it was typed, so it compiles again.
find(_From, #{pattern := none} = Pager) ->
    Pager#{message := <<"No previous regular expression">>};
find(From, #{pattern := Pattern, top := {Line, _}, lines := Lines} = Pager) ->
    {ok, MP} = compile(Pattern),
    Last = line_count(Lines),
    Order = case From of
                from_top -> lists:seq(Line, max(Line - 1, Last));
                after_top -> lists:seq(Line + 1, max(Line, Last));
                before_top -> lists:seq(min(Line - 1, Last), 1, -1)
            end,
    try first_match(Order, MP, Lines) of
        none -> Pager#{message := <<"Pattern not found">>};
        Found -> Pager#{top := {Found, 0}}
    catch
        throw:too_complex -> Pager#{message := <<"Pattern too complex">>}
    end.

first_match([], _MP, _Lines) ->
    none;
first_match([N | Rest], MP, Lines) ->
    case re:run(line(N, Lines), MP, [{capture, none}, report_errors, {match_limit, ?MATCH_LIMIT},
                                     {match_limit_recursion, ?RECURSION_LIMIT}]) of
        match -> N;
        nomatch -> first_match(Rest, MP, Lines);
        {error, _Limit} -> throw(too_complex)
    end.

%%% Places in the file

%% The rows of text a window shows: the terminal's less the prompt's.
window(#{size := {Rows, _}}) -> max(Rows - 1, 1).

columns(#{size := {_, Columns}}) -> Columns.

%% Count rows forward from a place, stopping past the last line.
advance(Place, 0, _Pager) ->
    Place;
advance({Line, _}, _Count, #{lines := Lines}) when Line > tuple_size(element(2, Lines)) ->
    {line_count(Lines) + 1, 0};
advance({Line, Row}, Count, #{lines := Lines} = Pager) ->
    case Row + 1 < row_count(line(Line, Lines), columns(Pager)) of
        true -> advance({Line, Row + 1}, Count - 1, Pager);
        false -> advance({Line + 1, 0}, Count - 1, Pager)
    end.

%% Count rows back from a place, stopping at the first.
retreat(Place, 0, _Pager) ->
    Place;
retreat({1, 0}, _Count, _Pager) ->
    {1, 0};
retreat({Line, Row}, Count, Pager) when Row > 0 ->
    retreat({Line, Row - 1}, Count - 1, Pager);
retreat({Line, 0}, Count, #{lines := Lines} = Pager) ->
    retreat({Line - 1, row_count(line(Line - 1, Lines), columns(Pager)) - 1}, Count - 1, Pager).

%% The first row shown when the window ends at the file's last row.
last_top(#{lines := Lines} = Pager) ->
    retreat({line_count(Lines) + 1, 0}, window(Pager), Pager).

%% Whether the window shows the file's last row.
at_end(#{top := Top, lines := Lines} = Pager) ->
    advance(Top, window(Pager), Pager) =:= {line_count(Lines) + 1, 0}.

%%% The screen

-doc """
The whole screen: the terminal's home and clear sequences, the window's
rows, each ended by a newline, and the prompt's line, on which the
cursor stays.
""".
-spec screen(pager()) -> iodata().
screen(#{top := {Line, Row}} = Pager) ->
    Shown = window_rows(Line, Row, window(Pager), Pager),
    Filler = lists:duplicate(window(Pager) - length(Shown), <<"~">>),
    [?HOME_CLEAR, [[Text, $\n] || Text <- Shown ++ Filler], prompt(Pager)].

window_rows(_Line, _Skip, Wanted, _Pager) when Wanted =< 0 ->
    [];
window_rows(Line, _Skip, _Wanted, #{lines := Lines}) when Line > tuple_size(element(2, Lines)) ->
    [];
window_rows(Line, Skip, Wanted, #{lines := Lines} = Pager) ->
    Rows = fold(line(Line, Lines), columns(Pager), Skip, Wanted),
    Rows ++ window_rows(Line + 1, 0, Wanted - length(Rows), Pager).

prompt(#{mode := {search, Text}}) ->
    [$/, notation(Text)];
prompt(#{message := Message}) when Message =/= none ->
    Message;
prompt(#{name := Name, first := First} = Pager) ->
    Named = First andalso Name =/= none,
    case {Named, at_end(Pager)} of
        {true, true} -> [notation(Name), <<" (END)">>];
        {true, false} -> notation(Name);
        {false, true} -> <<"(END)">>;
        {false, false} -> <<":">>
    end.

-doc "Text in less's notation on one line, a tab as spaces to its stop.".
-spec notation(binary()) -> iodata().
notation(Text) ->
    fold(Text, infinity, 0, 1).

-doc """
A line folded into the screen rows of Columns columns that show it, at
least one: each character takes a column, a tab runs to the next stop,
and a token in less's notation is never split between rows.
""".
-spec rows(binary(), pos_integer()) -> [iodata()].
rows(Line, Columns) ->
    fold(Line, Columns, 0, infinity).

%% The number of rows a line folds into. A line of printable ASCII alone,
%% the common case, takes one column a byte, so the count is arithmetic;
%% any other line is walked without keeping its rows.
row_count(Line, Columns) ->
    case re:run(Line, <<"[^\x20-\x7e]">>, [{capture, none}]) of
        nomatch -> max(1, (byte_size(Line) + Columns - 1) div Columns);
        match -> count_rows(Line, Columns, 0, 1)
    end.

count_rows(Bytes, Columns, Used, Rows) ->
    case next_cell(Bytes) of
        done ->
            Rows;
        {Cell, More} ->
            case place_cell(Cell, Columns, Used) of
                {fits, Width, _Shown} -> count_rows(More, Columns, Used + Width, Rows);
                full -> count_rows(Bytes, Columns, 0, Rows + 1)
            end
    end.

%% Folds a line's cells into rows: passes over the first Skip rows, then
%% keeps at most Wanted rows, each iodata, and stops.
fold(Bytes, Columns, Skip, Wanted) ->
    fold(Bytes, Columns, Skip, Wanted, 0, [], [], 0).

fold(_Bytes, _Columns, _Skip, Wanted, _Used, _Row, Rows, Wanted) ->
    lists:reverse(Rows);
fold(Bytes, Columns, Skip, Wanted, Used, Row, Rows, Kept) ->
    case {next_cell(Bytes), Skip} of
        {done, 0} ->
            lists:reverse([lists:reverse(Row) | Rows]);
        {done, _Skipping} ->
            lists:reverse(Rows);
        {{Cell, More}, _} ->
            case {place_cell(Cell, Columns, Used), Skip} of
                {{fits, Width, _Shown}, Skipping} when Skipping > 0 ->
                    fold(More, Columns, Skip, Wanted, Used + Width, Row, Rows, Kept);
                {{fits, Width, Shown}, 0} ->
                    fold(More, Columns, 0, Wanted, Used + Width, [Shown | Row], Rows, Kept);
                {full, Skipping} when Skipping > 0 ->
                    fold(Bytes, Columns, Skip - 1, Wanted, 0, [], Rows, Kept);
                {full, 0} ->
                    fold(Bytes, Columns, 0, Wanted, 0, [], [lists:reverse(Row) | Rows], Kept + 1)
            end
    end.

%% Whether a cell fits at column Used, with its width and what it shows;
%% a tab runs to the next stop or the row's end, and a row holds at least
%% one cell.
place_cell(tab, Columns, Used) when Columns =:= infinity; Used < Columns ->
    Spaces = case Columns of
                 infinity -> ?TAB - Used rem ?TAB;
                 _ -> min(?TAB - Used rem ?TAB, Columns - Used)
             end,
    {fits, Spaces, binary:copy(<<" ">>, Spaces)};
place_cell(tab, _Columns, _Used) ->
    full;
place_cell({Width, Shown}, Columns, Used) when Columns =:= infinity; Used =:= 0; Used + Width =< Columns ->
    {fits, Width, Shown};
place_cell({_Width, _Shown}, _Columns, _Used) ->
    full.

%% The next of a line's characters, as a cell: a tab is laid out
%% by place_cell/3; a C0 control or DEL shows as `^X` and a byte that is
%% not valid UTF-8 as `<NN>`, both in standout, another unsafe code point
%% as `<U+NNNN>`, as less's LESSBINFMT and LESSUTFBINFMT defaults write
%% them.
next_cell(<<>>) ->
    done;
next_cell(<<$\t, Rest/binary>>) ->
    {tab, Rest};
next_cell(<<C, Rest/binary>>) when C < 16#20 ->
    {standout([$^, C + 16#40]), Rest};
next_cell(<<127, Rest/binary>>) ->
    {standout(<<"^?">>), Rest};
next_cell(<<C/utf8, Rest/binary>> = Bytes) ->
    case erx_text:unsafe(C) of
        true ->
            Token = iolist_to_binary([<<"<U+">>, hex(C, 4), $>]),
            {{byte_size(Token), Token}, Rest};
        false ->
            {{1, binary:part(Bytes, 0, byte_size(Bytes) - byte_size(Rest))}, Rest}
    end;
next_cell(<<Byte, Rest/binary>>) ->
    {standout([$<, hex(Byte, 2), $>]), Rest}.

standout(Text) ->
    Shown = iolist_to_binary(Text),
    {byte_size(Shown), [?STANDOUT, Shown, ?STANDOUT_END]}.

%% Upper-case hexadecimal digits, at least Digits of them.
hex(Value, Digits) ->
    Text = integer_to_binary(Value, 16),
    [binary:copy(<<"0">>, max(0, Digits - byte_size(Text))), Text].
