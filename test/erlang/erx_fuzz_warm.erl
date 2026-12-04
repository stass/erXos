%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The warm-up of a fuzz target that counts atoms. A round must make no atom, and loading
%% a module makes some, so a target loads the modules its rounds can reach before the
%% first round: erx_fuzz_warm:closure(?MODULE) loads the target, the module it tests and
%% every module a remote call or a literal fun M:F/A in either names, and every module
%% those name in turn. What a module calls is read from its compiled file, so the set
%% follows the code and the target keeps no list of its own. A module with no file to
%% load (one the fuzz driver did not compile) is left to fail with undef in the round
%% that calls it, which names it. A module reached only through apply/3 on a computed
%% name is not followed.

-module(erx_fuzz_warm).
-export([closure/1, callees/1]).

-spec closure(module()) -> ok.
closure(Module) ->
    {module, Module} = code:ensure_loaded(Module),
    load(calls(Module), #{Module => true}).

load([], _Loaded) ->
    ok;
load([Module | Rest], Loaded) when is_map_key(Module, Loaded) ->
    load(Rest, Loaded);
load([Module | Rest], Loaded) ->
    case code:ensure_loaded(Module) of
        {module, Module} -> load(calls(Module) ++ Rest, Loaded#{Module => true});
        {error, _} -> load(Rest, Loaded#{Module => true})
    end.

%% Prints the modules the compiled files of Names (module names, as -run passes them)
%% call, one per line: the fuzz drivers' compile step (tools/lib/erx/fuzz_warm.rb)
%% follows them to find the sources a target needs, so it reads the same calls this
%% module loads by.
-spec callees([string()]) -> ok.
callees(Names) ->
    Called = lists:usort(lists:append([calls(list_to_atom(Name)) || Name <- Names])),
    lists:foreach(fun(Module) -> io:format("~s~n", [Module]) end, Called).

%% The modules the compiled file of Module calls: its imports, and the modules of the
%% literal funs M:F/A in its code, which are literals rather than imports. A preloaded
%% module has no file to read.
calls(Module) ->
    case code:which(Module) of
        File when is_list(File) ->
            {ok, {Module, [{imports, Calls}]}} = beam_lib:chunks(File, [imports]),
            {beam_file, Module, _Exports, _Attributes, _Info, Code} = beam_disasm:file(File),
            lists:usort([Callee || {Callee, _Function, _Arity} <- Calls] ++ fun_modules(Code, []));
        _Preloaded ->
            []
    end.

%% The modules of the external funs anywhere in a disassembled module's code.
fun_modules(Term, Acc) when is_function(Term) ->
    case erlang:fun_info(Term, type) of
        {type, external} -> [element(2, erlang:fun_info(Term, module)) | Acc];
        {type, local} -> Acc
    end;
fun_modules(Term, Acc) when is_tuple(Term) ->
    fun_modules(tuple_to_list(Term), Acc);
fun_modules(Term, Acc) when is_map(Term) ->
    fun_modules(maps:to_list(Term), Acc);
fun_modules([Head | Tail], Acc) ->
    fun_modules(Tail, fun_modules(Head, Acc));
fun_modules(_Leaf, Acc) ->
    Acc.
