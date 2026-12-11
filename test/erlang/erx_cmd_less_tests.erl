%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_less_tests).
-moduledoc """
EUnit cases of the command shell's `less` (erx_cmd_less,
docs/design-shell.md, "Text commands"): a file's lines, their folding and
notation, a file's control bytes never reaching the screen raw, and the
pager's keys against a model, over every state the keys reach from the
top of a small file.
""".

-include_lib("eunit/include/eunit.hrl").

-define(SIZE, {4, 10}).
-define(WINDOW, 3).

%%% Lines and rows

lines_test() ->
    Lines = fun(Bytes) ->
                    Index = erx_cmd_less:lines(Bytes),
                    [erx_cmd_less:line(N, Index) || N <- lists:seq(1, erx_cmd_less:line_count(Index))]
            end,
    ?assertEqual([], Lines(<<>>)),
    ?assertEqual([<<>>], Lines(<<"\n">>)),
    ?assertEqual([<<"a">>, <<>>, <<"b">>], Lines(<<"a\r\n\nb">>)),
    ?assertEqual([<<"a\rb">>], Lines(<<"a\rb\n">>)).

%% A line of a megabyte folds by arithmetic and draws only the rows shown.
long_line_test() ->
    Line = binary:copy(<<"0123456789">>, 100000),
    Pager = erx_cmd_less:new(erx_cmd_less:lines(<<Line/binary, "\nend\n">>), none, {4, 10}),
    {continue, Last} = erx_cmd_less:input(<<"G">>, Pager),
    ?assertEqual(<<"\e[H\e[2J0123456789\n0123456789\nend\n(END)">>, screen(Last)),
    {continue, Back} = erx_cmd_less:input(<<"b">>, Last),
    ?assertEqual(<<"\e[H\e[2J0123456789\n0123456789\n0123456789\n:">>, screen(Back)).

%% Backspace takes back a whole UTF-8 character of a pattern.
backspace_test() ->
    {continue, Typed} = erx_cmd_less:input(<<"/a", 16#c3, 16#a9, 127>>, pager()),
    ?assertEqual(<<"/a">>, prompt(Typed)).

rows_test() ->
    Rows = fun(Line, Columns) -> [iolist_to_binary(Row) || Row <- erx_cmd_less:rows(Line, Columns)] end,
    ?assertEqual([<<>>], Rows(<<>>, 10)),
    ?assertEqual([<<"abcde">>, <<"fg">>], Rows(<<"abcdefg">>, 5)),
    ?assertEqual([<<"a       b">>], Rows(<<"a\tb">>, 10)),
    ?assertEqual([<<"a   ">>, <<"    ">>, <<"b">>], Rows(<<"a\t\tb">>, 4)),
    %% A token is never split between rows.
    ?assertEqual([<<"abc">>, <<"\e[7m^A\e[27md">>], Rows(<<"abc", 1, "d">>, 4)),
    ?assertEqual([<<"\xc3\xa9t\xc3\xa9">>], Rows(<<"\xc3\xa9t\xc3\xa9">>, 3)).

%% Every control byte, C1 control, bidirectional override and byte of
%% invalid UTF-8 of a file shows in less's notation, as does its name on the
%% prompt; the screen's only escape sequences are its own.
control_bytes_test() ->
    File = <<"\e]52;c;aGk=\^G\e[2J", 16#9b, "31m", 16#c2, 16#9b, 16#7f, 16#e2, 16#80, 16#ae, "x\n">>,
    Pager = erx_cmd_less:new(erx_cmd_less:lines(File), <<"f\e[1m">>, {3, 200}),
    Own = strip_own(iolist_to_binary(erx_cmd_less:screen(Pager))),
    ?assertEqual(<<"^[]52;c;aGk=^G^[[2J<9B>31m<U+009B>^?<U+202E>x\n~\nf^[[1m (END)">>, Own).

%% The screen with the pager's own sequences taken out.
strip_own(Screen) ->
    iolist_to_binary(re:replace(Screen, <<"\e\\[H\e\\[2J|\e\\[7m|\e\\[27m">>, <<>>, [global])).

%% A key sequence cut between two reads is one key.
split_sequence_test() ->
    Pager = pager(),
    {continue, Half} = erx_cmd_less:input(<<"\e[">>, Pager),
    ?assertEqual(screen(Pager), screen(Half)),
    {continue, Down} = erx_cmd_less:input(<<"B">>, Half),
    {continue, J} = erx_cmd_less:input(<<"j">>, Pager),
    ?assertEqual(screen(J), screen(Down)).

%% Escape leaves the pattern's prompt; `q` drops what was typed after it.
escape_and_quit_test() ->
    Pager = pager(),
    {continue, Typing} = erx_cmd_less:input(<<"/x">>, Pager),
    ?assertEqual(<<"/x">>, prompt(Typing)),
    {continue, Left} = erx_cmd_less:input(<<"\e">>, Typing),
    ?assertEqual(<<":">>, prompt(Left)),
    ?assertMatch({quit, _}, erx_cmd_less:input(<<"qj">>, Pager)).

pager() -> erx_cmd_less:new(erx_cmd_less:lines(file()), <<"f">>, ?SIZE).
screen(Pager) -> iolist_to_binary(erx_cmd_less:screen(Pager)).
prompt(Pager) -> lists:last(binary:split(screen(Pager), <<"\n">>, [global])).

%%% The keys against a model

%% Seven lines, which fold into nine rows of ten columns, three of which a
%% window of a 4-line terminal shows.
file() ->
    <<"alpha\nx one\n\tlong line here x\n\nox two\n\e[31mred\nend o\n">>.

%% Each key the model knows, as the terminal sends it.
inputs() ->
    [<<" ">>, <<"f">>, <<"\e[6~">>, <<"b">>, <<"\e[5~">>, <<"j">>, <<"\r">>, <<"\e[B">>, <<"k">>, <<"\e[A">>,
     <<"g">>, <<"G">>, <<"n">>, <<"N">>, <<"z">>, <<"\e[C">>, <<"/">>, <<"x">>, <<"o">>, <<127>>, <<"q">>].

%% Every state the keys reach from the top of the file, with at most two
%% characters of a pattern typed, each `x` or `o`: the pager's screen is the model's at each,
%% and `q` quits from each paging state alone.
model_test_() ->
    {timeout, 60, fun model/0}.

model() ->
    Rows = model_rows(),
    ?assertEqual(9, length(Rows)),
    Start = #{t => 0, mode => paging, message => none, first => true, pattern => none},
    First = {pager(), Start},
    Visited = explore(queue:from_list([First]), Rows, #{First => true}),
    ?assert(map_size(Visited) > 50).

%% Breadth first, each pair of a pager and its model taken once.
explore(Queue, Rows, Visited) ->
    case queue:out(Queue) of
        {empty, _} ->
            Visited;
        {{value, {Pager, Model}}, Rest} ->
            ?assertEqual(model_screen(Model, Rows), screen(Pager)),
            New = [Next || Input <- inputs(), {true, Next} <- [step(Input, Pager, Model, Rows)],
                           not is_map_key(Next, Visited)],
            Unique = lists:usort(New),
            explore(queue:join(Rest, queue:from_list(Unique)), Rows,
                    maps:merge(Visited, maps:from_keys(Unique, true)))
    end.

step(
Input, Pager, Model, Rows) ->
    case {erx_cmd_less:input(Input, Pager), model_key(Input, Model#{message := none}, Rows)} of
        {{quit, _}, quit} -> false;
        {{continue, Next}, #{} = NextModel} -> typed(NextModel) andalso {true, {Next, NextModel#{first := false}}}
    end.

%% Whether the model's pattern, if one is being typed, is at most two
%% characters, each x or o.
typed(#{mode := {search, Text}}) ->
    byte_size(Text) =< 2 andalso lists:all(fun(C) -> C =:= $x orelse C =:= $o end, binary_to_list(Text));
typed(#{}) ->
    true.

%% The file's rows, each with its line.
model_rows() ->
    Index = erx_cmd_less:lines(file()),
    Lines = [erx_cmd_less:line(N, Index) || N <- lists:seq(1, erx_cmd_less:line_count(Index))],
    [{N, iolist_to_binary(Row)} || {N, Line} <- lists:enumerate(Lines), Row <- erx_cmd_less:rows(Line, 10)].

model_key(Input, #{mode := {search, Text}} = M, Rows) ->
    case Input of
        <<"\r">> -> model_search(Text, M#{mode := paging}, Rows);
        <<127>> when Text =:= <<>> -> M#{mode := paging};
        <<127>> -> M#{mode := {search, binary:part(Text, 0, byte_size(Text) - 1)}};
        <<C>> when C >= $\s -> M#{mode := {search, <<Text/binary, C>>}};
        _ -> M
    end;
model_key(Input, #{t := T} = M, Rows) ->
    Max = max(0, length(Rows) - ?WINDOW),
    Forward = fun(N) -> M#{t := max(T, min(T + N, Max))} end,
    Back = fun(N) -> M#{t := max(0, T - N)} end,
    if
        Input =:= <<" ">>; Input =:= <<"f">>; Input =:= <<"\e[6~">> -> Forward(?WINDOW);
        Input =:= <<"b">>; Input =:= <<"\e[5~">> -> Back(?WINDOW);
        Input =:= <<"j">>; Input =:= <<"\r">>; Input =:= <<"\e[B">> -> Forward(1);
        Input =:= <<"k">>; Input =:= <<"\e[A">> -> Back(1);
        Input =:= <<"g">> -> M#{t := 0};
        Input =:= <<"G">> -> M#{t := Max};
        Input =:= <<"n">> -> model_repeat(forward, M, Rows);
        Input =:= <<"N">> -> model_repeat(backward, M, Rows);
        Input =:= <<"/">> -> M#{mode := {search, <<>>}};
        Input =:= <<"q">> -> quit;
        true -> M
    end.

model_search(<<>>, #{pattern := none} = M, _Rows) -> M;
model_search(<<>>, M, Rows) -> model_repeat(forward, M, Rows);
model_search(Text, M, Rows) -> model_repeat(from_top, M#{pattern := Text}, Rows).

model_repeat(_Direction, #{pattern := none} = M, _Rows) ->
    M#{message := <<"No previous regular expression">>};
model_repeat(Direction, #{pattern := Pattern, t := T} = M, Rows) ->
    {Line, _} = lists:nth(T + 1, Rows),
    Matching = lists:usort([N || {N, _} <- Rows, binary:match(line(N), Pattern) =/= nomatch,
                                 (Direction =:= forward andalso N > Line)
                                     orelse (Direction =:= from_top andalso N >= Line)
                                     orelse (Direction =:= backward andalso N < Line)]),
    case {Direction, Matching} of
        {_, []} -> M#{message := <<"Pattern not found">>};
        {backward, _} -> M#{t := first_row(lists:last(Matching), Rows)};
        {_, [Found | _]} -> M#{t := first_row(Found, Rows)}
    end.

line(N) -> erx_cmd_less:line(N, erx_cmd_less:lines(file())).

first_row(Line, Rows) ->
    length(lists:takewhile(fun({N, _}) -> N < Line end, Rows)).

model_screen(#{t := T, mode := Mode, message := Message, first := First}, Rows) ->
    Shown = [Text || {_, Text} <- lists:sublist(Rows, T + 1, ?WINDOW)],
    Filler = lists:duplicate(?WINDOW - length(Shown), <<"~">>),
    End = T + ?WINDOW >= length(Rows),
    Prompt = case {Mode, Message, First, End} of
                 {{search, Text}, _, _, _} -> [$/, Text];
                 {paging, none, true, true} -> <<"f (END)">>;
                 {paging, none, true, false} -> <<"f">>;
                 {paging, none, false, true} -> <<"(END)">>;
                 {paging, none, false, false} -> <<":">>;
                 {paging, _, _, _} -> Message
             end,
    iolist_to_binary([<<"\e[H\e[2J">>, [[Text, $\n] || Text <- Shown ++ Filler], Prompt]).

%%% The command

%% Standard input is not the terminal and the session has no terminal to
%% open, as at the system shell's console: less cannot take keys, so it
%% writes the file whole and unpaged, in its notation, never paged.
no_terminal_to_open_test() ->
    Dir = erx_test_dir:new(),
    ok = file:write_file(filename:join(Dir, "f"), <<"one\n\e]0;x", 7, "\n">>),
    Test = self(),
    Ctx = #{name => <<"less">>, cwd => list_to_binary(Dir), env => #{}, facets => #{},
            stdin => null, stdout => {tty, fun(Bytes) -> Test ! {out, Bytes}, ok end}, stderr => closed},
    ?assertEqual(ok, erx_cmd_less:run([<<"f">>], Ctx)),
    Out = iolist_to_binary(receive {out, Bytes} -> Bytes after 1000 -> error(no_output) end),
    ?assertEqual(nomatch, binary:match(Out, <<"\e[H">>)),
    ?assertEqual(<<"one\n\e[7m^[\e[27m]0;x\e[7m^G\e[27m\n">>, Out).
