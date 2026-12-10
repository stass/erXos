%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The differential oracle of the C resolver (liberx/erx_resolve.c,
%% docs/design-file-requests.md, "One resolver"): erx_path, the same
%% contract in Erlang, resolves each case, and every walk, link read and
%% action it makes is written down. test/fixtures/resolve_driver.c replays
%% the same case through the C resolver, answering each of its requests
%% with the reply erx_path was given, and must make the same requests and
%% actions in the same order.
%%
%% A case is a model tree, a table over it (some entries marked nofollow),
%% a working directory and a path drawn from erx_path_fuzz's generators,
%% with a random operation, FOLLOW and WILLBEDIR. A third of the cases
%% answer some walks and link reads with hostile replies (short, cut,
%% ending on a link, failing, raw link texts) and resume a target or a
%% parent with them. The measure case is the worst path of
%% docs/track/performance.dl's erx_path item: 250 directories deep, 700
%% `b/..` pairs, and a last name that is a link to the path itself.
%%
%% Cases go to CasesFile, one block each; erx_path's trace goes to
%% ExpectFile, in the lines the driver prints.

-module(erx_resolve_diff).
-export([write/1, measure/1]).

-define(CASES, 3000).
-define(ERRNOS, [enoent, enotdir, eio, eacces]).

write([Seed, CasesFile, ExpectFile]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    emit([one_case(N) || N <- lists:seq(1, ?CASES)] ++ [long_case(?CASES + 1)], CasesFile, ExpectFile).

measure([CasesFile, ExpectFile]) ->
    emit([worst_case()], CasesFile, ExpectFile).

emit(Cases, CasesFile, ExpectFile) ->
    ok = file:write_file(CasesFile, [In || {In, _} <- Cases]),
    ok = file:write_file(ExpectFile, [Out || {_, Out} <- Cases]).

one_case(N) ->
    Tree = erx_path_tree:new(erx_path_fuzz:tree(3)),
    {NS, Table0} = erx_path_model:namespace(erx_path_fuzz:table(Tree), Tree),
    Table = [mark(Entry) || Entry <- Table0],
    Cwd = erx_path_fuzz:cwd(NS),
    Path = case rand:uniform(5) of
               1 -> erx_path_fuzz:raw_bytes();
               2 -> erx_path_fuzz:path();
               _ -> erx_path_fuzz:steered_path(NS, erx_path_model:cwd(Cwd, NS))
           end,
    Op = pick([lookup, create, delete, rename]),
    Flags = #{follow => rand:uniform(2) =:= 1, willbedir => rand:uniform(2) =:= 1},
    Hostile = rand:uniform(3) =:= 1,
    record(N, Tree, Table, Cwd, Path, Op, Flags, Hostile).

mark(Entry) ->
    case rand:uniform(6) of
        1 -> Entry#{nofollow => true};
        _ -> Entry
    end.

%% A working directory of 12 names of 250 bytes whose first is a link, and
%% a path y/.. and 12 more such names: the walk of y meets the link, and
%% the names after it with the path's rest leave no room for any link text,
%% so the resolution answers enametoolong without reading the link.
long_case(N) ->
    Cwd = lists:duplicate(12, binary:copy(<<"n">>, 250)),
    Path = iolist_to_binary(["y/..", [["/", binary:copy(<<"m">>, 250)] || _ <- lists:seq(1, 12)]]),
    Tree = erx_path_tree:new(#{hd(Cwd) => {link, <<"q">>}}),
    record(N, Tree, [#{point => [], root => []}], Cwd, Path, lookup,
           #{follow => true, willbedir => false}, false).

%% The worst path: from "/", a chain of 250 directories named a, 700 pairs
%% "b/.." in the last, and then l, a link in it whose text is the path
%% itself, so every pass retraces the chain for each b and the 33rd link
%% answers eloop.
worst_case() ->
    Path = iolist_to_binary(["/", lists:join("/", lists:duplicate(250, "a")),
                             binary:copy(<<"/b/..">>, 700), "/l"]),
    Leaf = #{<<"b">> => #{}, <<"l">> => {link, Path}},
    Spec = lists:foldl(fun(_, Below) -> #{<<"a">> => Below} end, Leaf, lists:seq(1, 250)),
    Table = [#{point => [], root => []}],
    record(0, erx_path_tree:new(Spec), Table, [], Path, lookup,
           #{follow => true, willbedir => false}, false).

%% Resolves the case with erx_path, logging each callback with its reply and
%% each action, and returns the case's input block and its expected trace.
record(N, Tree, Table, Cwd, Path, Op, Flags, Hostile) ->
    put(trace, []),
    Callbacks = #{walk => fun(Entry, Names) ->
                                  Reply = answer(Hostile, fun() -> erx_path_tree:walk(Tree, Names) end,
                                                 fun hostile_walk/0),
                                  log({walk, index(Entry, Table), Names, Reply}),
                                  Reply
                          end,
                  read_link => fun(Entry, Names) ->
                                       Reply = answer(Hostile, fun() -> erx_path_tree:read_link(Tree, Names) end,
                                                      fun hostile_link/0),
                                       log({read_link, index(Entry, Table), Names, Reply}),
                                       Reply
                               end},
    Action = traced(erx_path:resolve(Path, Op, Flags, Table, Cwd, Callbacks), Table),
    case Hostile of
        true -> hostile_execute(Action, Tree, 6);
        false -> erx_path_tree:execute(Action, Tree, maps:get(follow, Flags))
    end,
    Trace = lists:reverse(get(trace)),
    Head = io_lib:format("case ~b~n", [N]),
    In = [Head,
          [io_lib:format("entry ~s ~s ~b~n", [hex_names(P), hex_names(R), nofollow(E)])
           || #{point := P, root := R} = E <- Table],
          io_lib:format("cwd ~s~npath ~s~nop ~s ~b ~b~n",
                        [hex_names(Cwd), hex(Path), Op, bit(maps:get(follow, Flags)),
                         bit(maps:get(willbedir, Flags))]),
          [reply_line(Event) || Event <- Trace], "end\n"],
    Out = [Head, [action_line(Event) || Event <- Trace], "end\n"],
    {In, Out}.

answer(true, Model, Hostile) ->
    case rand:uniform(3) of
        1 -> Hostile();
        _ -> Model()
    end;
answer(false, Model, _) ->
    Model().

hostile_walk() ->
    {[pick([directory, directory, directory, link, other]) || _ <- lists:seq(1, rand:uniform(6) - 1)],
     pick([ok, ok, {error, pick(?ERRNOS)}])}.

hostile_link() ->
    pick([{ok, erx_path_fuzz:raw_bytes()}, {ok, erx_path_fuzz:path()}, {error, pick(?ERRNOS)}]).

%% Calls a target's or a parent's resumption with hostile or tree replies,
%% at most Fuel times.
hostile_execute(_, _, 0) ->
    ok;
hostile_execute({target, _, Names, Resume}, Tree, Fuel) ->
    resume(Resume, Names, Tree, Fuel);
hostile_execute({parent, _, Names, Last, Resume}, Tree, Fuel) ->
    resume(Resume, Names ++ [Last], Tree, Fuel);
hostile_execute(_, _, _) ->
    ok.

resume(Resume, Names, Tree, Fuel) ->
    case rand:uniform(3) of
        1 -> ok;
        2 -> hostile_execute(Resume(hostile_walk()), Tree, Fuel - 1);
        3 -> hostile_execute(Resume(erx_path_tree:walk(Tree, Names)), Tree, Fuel - 1)
    end.

%% An action with its resumption logged: each call logs its reply, then the
%% action it led to.
traced(Action, Table) ->
    log({action, Action, Table}),
    case Action of
        {target, Entry, Names, Resume} -> {target, Entry, Names, logging(Resume, Table)};
        {parent, Entry, Names, Last, Resume} -> {parent, Entry, Names, Last, logging(Resume, Table)};
        _ -> Action
    end.

logging(Resume, Table) ->
    fun(Reply) ->
            log({resume, Reply}),
            traced(Resume(Reply), Table)
    end.

log(Event) ->
    put(trace, [Event | get(trace)]).

index(Entry, Table) ->
    length(lists:takewhile(fun(E) -> E =/= Entry end, Table)).

%% The replies the driver hands the C resolver, in order.
reply_line({walk, _, _, Reply}) -> walk_reply(Reply);
reply_line({resume, Reply}) -> walk_reply(Reply);
reply_line({read_link, _, _, {ok, Text}}) -> io_lib:format("link ok ~s~n", [hex(Text)]);
reply_line({read_link, _, _, {error, Posix}}) -> io_lib:format("link err ~s~n", [Posix]);
reply_line({action, _, _}) -> [].

walk_reply({Kinds, End}) ->
    Letters = case [kind_letter(Kind) || Kind <- Kinds] of
                  [] -> "-";
                  Some -> Some
              end,
    Ending = case End of
                 ok -> ok;
                 {error, Posix} -> Posix
             end,
    io_lib:format("reply ~s ~s~n", [Letters, Ending]).

kind_letter(directory) -> $d;
kind_letter(link) -> $l;
kind_letter(other) -> $o.

%% The requests and actions, as the driver prints the C resolver's.
action_line({walk, I, Names, _}) -> line("walk", [I], Names);
action_line({read_link, I, Names, _}) -> line("link", [I], Names);
action_line({resume, _}) -> [];
action_line({action, {target, Entry, Names, _}, Table}) -> line("target", [index(Entry, Table)], Names);
action_line({action, {parent, Entry, Names, Last, _}, Table}) ->
    line("parent", [index(Entry, Table)], Names ++ [<<"|">>, Last]);
action_line({action, {top, Entry}, Table}) -> line("top", [index(Entry, Table)], []);
action_line({action, {empty_root, Place}, _}) -> line("empty_root", [], Place);
action_line({action, {error, Posix}, _}) -> io_lib:format("error ~s~n", [Posix]).

line(Kind, Numbers, Names) ->
    [Kind, [[" ", integer_to_list(I)] || I <- Numbers],
     [[" ", name_word(Name)] || Name <- Names], "\n"].

name_word(<<"|">>) -> "|";
name_word(Name) -> hex(Name).

hex_names(Names) -> hex(iolist_to_binary(lists:join(<<"/">>, Names))).

hex(<<>>) -> "-";
hex(Bytes) -> binary:encode_hex(Bytes, lowercase).

nofollow(#{nofollow := true}) -> 1;
nofollow(_) -> 0.

bit(true) -> 1;
bit(false) -> 0.

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).
