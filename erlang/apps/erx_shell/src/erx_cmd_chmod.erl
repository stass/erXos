%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_chmod).
-moduledoc """
`chmod [-R] mode file ...`: FreeBSD's chmod (bin/chmod) with its `-R`
(docs/design-shell.md, "Text commands").

The mode is octal, which replaces every mode bit, or symbolic, clauses
of `[ugoa]*[+-=][rwxXstugo]*` read as FreeBSD's setmode(3) reads them
(lib/libc/gen/setmode.c): compile/2 turns it into a list of steps once,
and apply_mode/3 runs the steps over a file's old mode. A clause with no
`ugoa` applies only the bits the session's umask leaves clear
(erx_shell_program:umask/0). A mode setmode(3) refuses is reported as
`chmod: invalid file mode: MODE`, status 1, before any file is touched.

Each file's new mode is set through file:change_mode/2, after its old
mode is read, and a file whose permission bits would not change is left
alone, as FreeBSD's chmod leaves it. file:change_mode/2 carries every
bit of 07777, the sticky bit among them. An operand that is a symbolic link
names the file it points to. Under `-R`, a directory's mode changes
before its names are read, as FreeBSD changes it at FTS_D, so a mode
that makes a directory readable reaches what it holds; the walk follows
no symbolic link and leaves each link's own mode alone, since erXos
gives a link no mode of its own to set. A file that could not be read or
changed is reported as `chmod: path: reason`, the path through the
line escape (erx_cmd:report/3), and the rest go on;
status, as FreeBSD's: 1 when any was reported.

As in FreeBSD's option loop, an argument such as `-w` or `-x,u+r`,
whose first letter after `-` is a mode letter, is the mode, not
options.
""".

-behaviour(erx_cmd).
-erx_command(chmod).
-erx_usage("chmod [-R] mode file ...").

-export([run/2]).
-export([compile/2, apply_mode/3]).

-include_lib("kernel/include/file.hrl").

%% setmode.c's STANDARD_BITS (the set-id bits and the three triplets) and S_ISTXT.
-define(STANDARD, 8#6777).
-define(STICKY, 8#1000).
-define(OTHER, 8#0007).
-define(ALLPERMS, 8#7777).

%% One step of a compiled mode, setmode.c's BITCMD: set or clear Bits,
%% set Bits when the old mode is a directory's or has an execute bit
%% (`X`), or copy a class's triplet (`u`, `g` or `o`) as it stands into
%% the classes Into, clearing and setting within Bits.
-type step() :: {set, integer()} | {clear, integer()} | {exec, integer()}
              | {copy, u | g | o, [u | g | o], integer(), Clear :: boolean(), Set :: boolean()}.
-type mode() :: [step()].
-export_type([mode/0]).

run(Args, Ctx) ->
    case arguments(Args, false) of
        {Recursive, Spec, [_ | _] = Files} ->
            case compile(Spec, erx_shell_program:umask()) of
                {ok, Mode} -> change(Files, Mode, Recursive, Ctx);
                error -> erx_cmd:say(Ctx, [<<"chmod: invalid file mode: ">>, erx_text:escape_line(Spec), $\n]),
                         {error, {reported, <<"1">>}}
            end;
        _ -> {error, usage}
    end.

%% FreeBSD's option loop: `-R`, then the mode and the files. An argument
%% whose first letter after `-` is a mode letter is the mode.
arguments([<<"--">>, Spec | Files], Recursive) -> {Recursive, Spec, Files};
arguments([<<"-", C, _/binary>> = Spec | Files], Recursive) when C =:= $g; C =:= $o; C =:= $r; C =:= $s;
                                                                   C =:= $t; C =:= $u; C =:= $w; C =:= $X;
                                                                   C =:= $x ->
    {Recursive, Spec, Files};
arguments([<<"-", Letters/binary>> | Rest], _Recursive) when Letters =/= <<>> ->
    case [L || <<L>> <= Letters, L =/= $R] of
        [] -> arguments(Rest, true);
        _ -> usage
    end;
arguments([Spec | Files], Recursive) -> {Recursive, Spec, Files};
arguments([], _Recursive) -> usage.

change(Files, Mode, Recursive, Ctx) ->
    Info = case Recursive of
               true -> fun file:read_link_info/1;
               false -> fun file:read_file_info/1
           end,
    Statuses = [operand(File, Info, Mode, Recursive, Ctx) || File <- Files],
    case lists:all(fun(Status) -> Status =:= ok end, Statuses) of
        true -> ok;
        false -> {error, {reported, <<"1">>}}
    end.

operand(File, Info, Mode, Recursive, Ctx) ->
    case Info(erx_cmd:path(Ctx, File)) of
        {ok, #file_info{} = Old} -> visit(File, Old, Mode, Recursive, Ctx);
        {error, Reason} -> report(Ctx, File, Reason)
    end.

%% A file's mode, then under -R a directory's names, each as an operand
%% under the directory's path. A symbolic link met under -R is left alone.
visit(_Path, #file_info{type = symlink}, _Mode, true, _Ctx) ->
    ok;
visit(Path, #file_info{type = Type, mode = Old}, Mode, Recursive, Ctx) ->
    Changed = set(Path, apply_mode(Mode, Old, Type =:= directory), Old, Ctx),
    Below = case Recursive andalso Type =:= directory of
                true -> below(Path, Mode, Ctx);
                false -> ok
            end,
    worst(Changed, Below).

below(Dir, Mode, Ctx) ->
    case file:list_dir(erx_cmd:path(Ctx, Dir)) of
        {ok, Names} ->
            lists:foldl(fun(Name, Status) ->
                                Path = <<Dir/binary, "/", (name(Name))/binary>>,
                                worst(Status, operand(Path, fun file:read_link_info/1, Mode, true, Ctx))
                        end, ok, lists:sort([name(Name) || Name <- Names]));
        {error, Reason} ->
            report(Ctx, Dir, Reason)
    end.

set(Path, New, Old, Ctx) ->
    case (New band ?ALLPERMS) =:= (Old band ?ALLPERMS) of
        true -> ok;
        false ->
            case file:change_mode(erx_cmd:path(Ctx, Path), New band ?ALLPERMS) of
                ok -> ok;
                {error, Reason} -> report(Ctx, Path, Reason)
            end
    end.

report(Ctx, Path, Reason) ->
    erx_cmd:report(Ctx, Path, Reason),
    error.

worst(ok, ok) -> ok;
worst(_, _) -> error.

name(Name) when is_binary(Name) -> Name;
name(Name) -> unicode:characters_to_binary(Name).

%%% The pure mode

-doc """
A mode operand compiled to its steps under Umask, or `error` where
FreeBSD's setmode(3) returns NULL: an empty mode, an octal number with a
non-octal digit or a bit past 07777, or a symbolic clause without an
operator.
""".
-spec compile(binary(), non_neg_integer()) -> {ok, mode()} | error.
compile(<<D, _/binary>> = Octal, _Umask) when D >= $0, D =< $9 ->
    case lists:all(fun(C) -> C >= $0 andalso C =< $7 end, binary_to_list(Octal)) of
        true ->
            case binary_to_integer(Octal, 8) of
                Perm when Perm band bnot ?ALLPERMS =:= 0 -> {ok, [{clear, ?ALLPERMS}, {set, Perm}]};
                _ -> error
            end;
        false -> error
    end;
compile(<<>>, _Umask) ->
    error;
compile(Symbolic, Umask) ->
    try {ok, clause(Symbolic, bnot Umask, 0, [])}
    catch throw:invalid -> error
    end.

%% A clause: its classes (`who`), then its actions.
clause(<<C, Rest/binary>>, Mask, Who, Acc) when C =:= $a; C =:= $u; C =:= $g; C =:= $o ->
    clause(Rest, Mask, Who bor who(C), Acc);
clause(Rest, Mask, Who, Acc) ->
    action(Rest, Mask, Who, Acc).

who($a) -> ?STANDARD;
who($u) -> 8#4700;
who($g) -> 8#2070;
who($o) -> ?OTHER.

%% An action: an operator and its permissions. After them the clause
%% ends at the end or a `,`, or another operator acts on the same classes.
action(<<Op, Rest/binary>>, Mask, Who, Acc) when Op =:= $+; Op =:= $-; Op =:= $= ->
    perms(Rest, #{op => Op, mask => Mask, who => Who band bnot ?STICKY, perm => 0, x => 0,
                  done => false}, Acc);
action(_Rest, _Mask, _Who, _Acc) ->
    throw(invalid).

perms(<<C, Rest/binary>>, #{perm := Perm} = A, Acc) when C =:= $r; C =:= $w; C =:= $x ->
    perms(Rest, A#{perm := Perm bor bits(C)}, Acc);
perms(<<$s, Rest/binary>>, #{perm := Perm, who := Who} = A, Acc) ->
    perms(Rest, A#{perm := Perm bor setid(Who, 8#6000)}, Acc);
perms(<<$t, Rest/binary>>, #{perm := Perm, who := Who} = A, Acc) ->
    Sticky = setid(Who, ?STICKY),
    perms(Rest, A#{perm := Perm bor Sticky, who := Who bor Sticky}, Acc);
perms(<<$X, Rest/binary>>, A, Acc) ->
    perms(Rest, A#{x := 8#111}, Acc);
%% A class letter copies that class's bits, after the permissions named
%% so far and, for `+`, a pending `X`.
perms(<<C, Rest/binary>>, #{op := Op, who := Who, mask := Mask, perm := Perm, x := X, done := Done} = A,
      Acc) when C =:= $u; C =:= $g; C =:= $o ->
    Flushed = [step(Op, Who, Perm, Mask) || Perm =/= 0],
    {Exec, Pending} = case Op =:= $+ andalso X =/= 0 of
                          true -> {[step($X, Who, X, Mask)], 0};
                          false -> {[], X}
                      end,
    perms(Rest, A#{perm := 0, x := Pending, done := Done orelse Op =:= $=},
          [Acc, Flushed, Exec, copy(C, Op, Who, Mask)]);
perms(Rest, #{op := Op, who := Who, mask := Mask, perm := Perm, x := X, done := Done}, Acc) ->
    Steps = [Acc, [step(Op, Who, Perm, Mask) || Perm =/= 0 orelse (Op =:= $= andalso not Done)],
             [step($X, Who, X, Mask) || X =/= 0]],
    case Rest of
        <<>> -> lists:flatten(Steps);
        <<$,, Next/binary>> -> clause(Next, Mask, 0, Steps);
        _ -> action(Rest, Mask, Who, Steps)
    end.

bits($r) -> 8#444;
bits($w) -> 8#222;
bits($x) -> 8#111.

%% `s` and `t` count unless the clause names only the other class.
setid(Who, Bits) when Who =:= 0; Who band bnot ?OTHER =/= 0 -> Bits;
setid(_Who, _Bits) -> 0.

%% setmode.c's addcmd(): a clause without classes acts on the bits the
%% umask leaves clear, and `=` clears its classes, or every standard bit,
%% before it sets.
step($=, Who, Perm, Mask) -> [{clear, nonzero(Who, ?STANDARD)}, step($+, Who, Perm, Mask)];
step($+, Who, Perm, Mask) -> {set, nonzero(Who, Mask) band Perm};
step($-, Who, Perm, Mask) -> {clear, nonzero(Who, Mask) band Perm};
step($X, Who, Perm, Mask) -> {exec, nonzero(Who, Mask) band Perm}.

copy(From, Op, Who, Mask) ->
    {Into, Bits} = case Who of
                       0 -> {[u, g, o], Mask};
                       _ -> {[Class || {Class, Read} <- [{u, 8#400}, {g, 8#040}, {o, 8#004}],
                                       Who band Read =/= 0], -1}
                   end,
    {copy, class(From), Into, Bits, Op =/= $+, Op =/= $-}.

class($u) -> u;
class($g) -> g;
class($o) -> o.

nonzero(0, Default) -> Default;
nonzero(Who, _Default) -> Who.

-doc """
The mode a compiled Mode makes of Old, setmode.c's getmode(): its steps
in order, `X` judged on Old and whether the file is a directory, a copy
on the mode as the steps before it left it.
""".
-spec apply_mode(mode(), integer(), boolean()) -> integer().
apply_mode(Mode, Old, Directory) ->
    lists:foldl(fun(Step, New) -> apply_step(Step, New, Old, Directory) end, Old, Mode).

apply_step({set, Bits}, New, _Old, _Directory) -> New bor Bits;
apply_step({clear, Bits}, New, _Old, _Directory) -> New band bnot Bits;
apply_step({exec, Bits}, New, Old, Directory) ->
    case Directory orelse Old band 8#111 =/= 0 of
        true -> New bor Bits;
        false -> New
    end;
apply_step({copy, From, Into, Bits, Clear, Set}, New, _Old, _Directory) ->
    Value = (New bsr shift(From)) band 7,
    Cleared = case Clear of
                  true -> lists:foldl(fun(Class, M) ->
                                              M band bnot ((triplet(Set, Value) bsl shift(Class)) band Bits)
                                      end, New, Into);
                  false -> New
              end,
    case Set of
        true -> lists:foldl(fun(Class, M) -> M bor ((Value bsl shift(Class)) band Bits) end, Cleared, Into);
        false -> Cleared
    end.

%% What a copy clears: the whole triplet for `=`, the copied bits for `-`.
triplet(true, _Value) -> 7;
triplet(false, Value) -> Value.

shift(u) -> 6;
shift(g) -> 3;
shift(o) -> 0.
