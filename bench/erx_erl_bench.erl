%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_erl_bench).
-moduledoc """
The Erlang workload rows' guest (docs/design-bench.md, "Workloads: real work and
the wire"): whole jobs a user runs, the same module on erXos's ERTS and on stock
OTP, each timed a sample at a time on the node's clock after Warmup untimed
samples and checked against what the generator wrote, never against what the
system answered:

  tar-extract  erl_tar:extract/2 of the source archive into a fresh directory;
               every member's bytes equal the digest list's
  compile      compile:file/2 of each module of the extracted archive in name
               order into a fresh directory, as `erlc *.erl` does; every compile
               answers {ok, Module} with the file's own name and the directory
               holds one .beam a module (the extraction is untimed)
  kv-fsync     dets:insert/2 of one record, a 16-byte key from a counter and a
               100-byte value, then dets:sync/1, into a fresh table; after the
               samples the table is reopened and every key reads its own value
  node         a new Erlang runtime booted to the end of a boot script of kernel
               and stdlib made from the generator's .rel: on erXos a domain made
               with erx_domain:create/1 from the spec given, whose boot names a
               script of the boot image's domain release, timed to its ready
               report and stopped untimed; elsewhere a node started with
               open_port/2 of erl on a script this system's systools makes
               (untimed), timed to the ready line its -eval prints once the
               boot script has run, then told to halt, untimed

A part the system lacks, found before any sample (a module not in the code path,
no parent for the scratch directory, a sync that answers enotsup, no erl and no
erx_domain), makes the cell unsupported with the part named; a check that
fails makes it failed, naming what differed. Every directory a cell makes is
removed after it. cells/2 runs under erx_bench_hist:run/1, which prints the
CLOCK line before these cells' BENCH lines.
""".

-export([main/1, cells/2]).

-define(KEY_BITS, 128).
-define(VALUE_WORDS, 25).
-define(NODE_READY, <<"erx_erl_bench ready">>).
-define(NODE_MS, 60000).
-define(LINE_BYTES, 256).

-type arguments() :: #{benchmark := binary(), warmup := non_neg_integer(), samples := pos_integer(),
                       cells := [#{operation := binary(), parameters := map()}],
                       tmp := binary(), data := binary(), archive => binary(), digests => binary(),
                       rel => binary(), erl => binary(), spec => map()}.

-doc """
A typed board run (docs/design-bench.md, "The program rows on the board"): this
module's cells as the image's plan gives them, with Words, the benchmark and the
boot's name as the walk typed them (erx_bench_hist:typed/2).
""".
-spec main([string()]) -> ok.
main(Words) -> erx_bench_hist:typed(?MODULE, Words).

-doc """
The cells for Arguments: the benchmark's name, the expensive profile's Warmup and
Samples, each Declared cell (its operation and the parameters the declaration gives
it), the scratch directories (tmp for the archive's rows and node's boot script, data
for kv-fsync, each removed and made again by the cell), and the generator's inputs: the
source archive and its digest list (file:consult/1 terms {Name, Md5Hex}), the start
.rel, and for node either erl, the stock emulator's erl, or spec, erx_domain:create/1's
spec less its id. Clock is erx_bench_hist's calibration.
""".
-spec cells(arguments(), map()) -> [map()].
cells(#{cells := Declared} = Arguments, Clock) ->
    [summary(Cell, Arguments, Clock, outcome(Cell, Arguments)) || Cell <- Declared].

outcome(#{operation := Operation, parameters := Parameters}, Arguments) ->
    Directory = directory(Operation, Arguments),
    try
        ok = probe(Operation, Directory, Arguments),
        ok = ok(file:make_dir(Directory), "the scratch directory was not made"),
        Taken = try
                    erx_bench_hist:online(Parameters, fun() -> run(Operation, Parameters, Directory, Arguments) end)
                catch
                    Kind:Error:Stack ->
                        _ = file:del_dir_r(Directory),
                        erlang:raise(Kind, Error, Stack)
                end,
        ok = ok(file:del_dir_r(Directory), "the cell's directory was not removed"),
        {measured, <<>>, Taken}
    catch
        throw:{Status, Why} when Status =:= failed; Status =:= unsupported -> {Status, Why, []};
        Class:Raised -> {failed, erx_bench_hist:reason("the cell raised", {Class, Raised}), []}
    end.

directory(<<"kv-fsync">>, #{data := Data}) -> <<Data/binary, "/erx-bench-kv">>;
directory(Operation, #{tmp := Tmp}) -> <<Tmp/binary, "/erx-bench-", Operation/binary>>.

%% What the cell needs of the system, looked for before any sample, and the inputs it
%% needs of the harness. A directory of the cell's own name left by a boot cut off
%% mid-run is removed first. A reason names no path, which a BENCH line cannot carry.
probe(Operation, Directory, Arguments) ->
    [loaded(Module) || Module <- modules(Operation, Arguments)],
    [maps:is_key(Input, Arguments) orelse throw({failed, erx_bench_hist:reason("no input", Input)})
     || Input <- inputs(Operation, Arguments)],
    ok = runnable(Operation, Arguments),
    filelib:is_dir(filename:dirname(Directory)) orelse throw({unsupported, parent(Operation)}),
    _ = file:del_dir_r(Directory),
    ok.

parent(<<"kv-fsync">>) -> <<"no data directory">>;
parent(_Operation) -> <<"no tmp directory">>.

inputs(<<"node">>, #{spec := _}) -> [];
inputs(<<"node">>, _) -> [rel];
inputs(<<"kv-fsync">>, _) -> [];
inputs(_Operation, _) -> [archive, digests].

%% node on stock OTP starts the emulator its erl names.
runnable(<<"node">>, #{spec := _}) -> ok;
runnable(<<"node">>, #{erl := Erl}) ->
    filelib:is_regular(Erl) orelse throw({unsupported, <<"no erl">>}),
    ok;
runnable(<<"node">>, _) -> throw({unsupported, <<"no erl">>});
runnable(_Operation, _Arguments) -> ok.

modules(<<"tar-extract">>, _) -> [erl_tar];
modules(<<"compile">>, _) -> [erl_tar, compile];
modules(<<"kv-fsync">>, _) -> [dets];
modules(<<"node">>, #{spec := _}) -> [erx_domain];
modules(<<"node">>, _) -> [systools];
modules(Operation, _) -> throw({failed, erx_bench_hist:reason("no such operation", Operation)}).

loaded(Module) ->
    case code:ensure_loaded(Module) of
        {module, Module} -> ok;
        _ -> throw({unsupported, iolist_to_binary([atom_to_binary(Module), " not in the code path"])})
    end.

%% Every sample's ticks, the warm-up's dropped. kv-fsync's table is held here, closed
%% after its samples whatever they did, and read back from its file once closed.
run(<<"kv-fsync">>, _Parameters, Directory, #{warmup := Warmup, samples := Samples}) ->
    File = table_file(Directory),
    Table = table(File),
    Taken = try
                samples(fun(N) -> stored(Table, N) end, Warmup, Samples)
            catch
                Class:Error:Stack ->
                    _ = dets:close(Table),
                    erlang:raise(Class, Error, Stack)
            end,
    ok = ok(dets:close(Table), "dets:close failed"),
    ok = reopened(File, Warmup + Samples),
    Taken;
run(Operation, Parameters, Directory, #{warmup := Warmup, samples := Samples} = Arguments) ->
    samples(act(Operation, Parameters, Directory, Arguments), Warmup, Samples).

samples(Act, Warmup, Samples) ->
    Taken = [Act(N) || N <- lists:seq(1, Warmup + Samples)],
    lists:nthtail(Warmup, Taken).

%% An operation's sample, as a fun from the sample's number to its ticks.
act(<<"tar-extract">>, _Parameters, Directory, #{archive := Archive} = Arguments) ->
    Digests = digests(Arguments),
    fun(_N) ->
        Out = fresh(Directory, <<"x">>),
        Ticks = time(fun() -> ok(erl_tar:extract(Archive, [{cwd, Out}]), "erl_tar:extract failed") end),
        ok = members(Out, Digests),
        Ticks
    end;
act(<<"compile">>, _Parameters, Directory, #{archive := Archive} = Arguments) ->
    Modules = [Name || {Name, _} <- digests(Arguments), filename:extension(Name) =:= ".erl"],
    fun(_N) ->
        Tree = binary_to_list(fresh(Directory, <<"tree">>)),
        ok = ok(erl_tar:extract(Archive, [{cwd, Tree}]), "erl_tar:extract failed"),
        Out = fresh(Directory, <<"out">>),
        Options = [{outdir, binary_to_list(Out)}, {i, filename:join(Tree, "include")}, deterministic, report_errors],
        Ticks = time(fun() -> [compiled(Tree, Module, Options) || Module <- Modules] end),
        ok = beams(Out, length(Modules)),
        Ticks
    end;
%% On erXos the domain's grant sets its schedulers, and a specification that raises S
%% ends the start (docs/design-runtime.md). A created domain's grant is capped by the
%% users share at 0.9 CPU, which rounds up to one scheduler, the cell's schedulers, so
%% the spec names no -S.
act(<<"node">>, _Parameters, _Directory, #{spec := Spec}) ->
    domain(Spec);
act(<<"node">>, #{schedulers := Schedulers}, Directory, #{rel := Rel} = Arguments) ->
    node(boot(Rel, Directory), Schedulers, Arguments).

%% kv-fsync's sample: record N inserted and synced.
stored(Table, N) ->
    Record = {key(N), value(N)},
    time(fun() ->
             ok = ok(dets:insert(Table, Record), "dets:insert failed"),
             ok = sync(dets:sync(Table))
         end).

%% kv-fsync's check once its table is closed: opened again from File, it holds every
%% key's own value.
reopened(File, Count) ->
    Again = table(File),
    Wrong = length([N || N <- lists:seq(1, Count), dets:lookup(Again, key(N)) =/= [{key(N), value(N)}]]),
    ok = ok(dets:close(Again), "dets:close failed"),
    Wrong =:= 0 orelse throw({failed, erx_bench_hist:reason("kv-fsync keys that read another value", Wrong)}),
    ok.

%% The digest list the generator wrote beside the archive, its names sorted: at least
%% one {Name, Md5Hex}, and nothing else, so a check never passes over an empty list.
digests(#{digests := Path}) ->
    case ok(file:consult(Path), "the digest list was not read") of
        [_ | _] = Terms ->
            [is_list(Name) andalso is_binary(Hex) orelse throw({failed, <<"the digest list is malformed">>})
             || {Name, Hex} <- Terms],
            length([T || {_, _} = T <- Terms]) =:= length(Terms) orelse throw({failed, <<"the digest list is malformed">>}),
            lists:sort(Terms);
        [] ->
            throw({failed, <<"the digest list is empty">>})
    end.

fresh(Directory, Name) ->
    Path = <<Directory/binary, $/, Name/binary>>,
    _ = file:del_dir_r(Path),
    ok = ok(file:make_dir(Path), "a sample's directory was not made"),
    Path.

members(Out, Digests) ->
    Differ = [Name || {Name, Hex} <- Digests, md5(filename:join(Out, Name)) =/= Hex],
    Differ =:= [] orelse throw({failed, erx_bench_hist:reason("members differ from the digest list", hd(Differ))}),
    ok.

md5(Path) ->
    case file:read_file(Path) of
        {ok, Bytes} -> binary:encode_hex(erlang:md5(Bytes), lowercase);
        {error, Why} -> Why
    end.

compiled(Tree, Name, Options) ->
    Expected = list_to_atom(filename:basename(Name, ".erl")),
    case compile:file(filename:join(Tree, Name), Options) of
        {ok, Expected} -> ok;
        Answer -> throw({failed, erx_bench_hist:reason("compile:file answered", {Name, Answer})})
    end.

beams(Out, Expected) ->
    Made = length(filelib:wildcard("*.beam", binary_to_list(Out))),
    Made =:= Expected orelse throw({failed, erx_bench_hist:reason("compile made beams, expected",
                                                                   {Made, Expected})}),
    ok.

%% A table is named by its file, so a table still open under that name is never
%% mistaken for one read back from the file.
table(File) -> ok(dets:open_file(File, [{file, File}, {type, set}]), "dets:open_file failed").

table_file(Directory) -> binary_to_list(<<Directory/binary, "/kv.dets">>).

key(N) -> <<N:?KEY_BITS>>.
value(N) -> binary:copy(<<N:32>>, ?VALUE_WORDS).

%% dets:sync/1 ends in file:sync/1; a file system without it is a part the system lacks.
sync(ok) -> ok;
sync({error, enotsup}) -> throw({unsupported, <<"file:sync answers enotsup">>});
sync(Answer) -> ok(Answer, "dets:sync failed").

%% The start boot script, made from Rel by this system's systools into Directory, as the
%% path -boot and create/1's boot take, without its extension.
boot(Rel, Directory) ->
    Name = filename:basename(binary_to_list(Rel), ".rel"),
    Copy = filename:join(binary_to_list(Directory), Name),
    _ = ok(file:copy(Rel, Copy ++ ".rel"), "the .rel was not copied"),
    case systools:make_script(Copy, [{outdir, binary_to_list(Directory)}, silent, no_warn_sasl]) of
        ok -> Copy;
        {ok, _Module, _Warnings} -> Copy;
        Answer -> throw({failed, erx_bench_hist:reason("systools made no boot script", Answer)})
    end.

%% A domain booted to the end of the boot script Spec names, which on erXos is one of the
%% boot image's domain release (erx_domain:create/1), as a fun from the sample's number to
%% its ticks; the sample ends, untimed, once the stopped domain's pid is down.
domain(Spec) ->
    fun(N) ->
        Id = iolist_to_binary(["erx-bench-start-", integer_to_binary(N)]),
        Start = erlang:monotonic_time(),
        Domain = case erx_domain:create(Spec#{name => Id, boot_timeout => ?NODE_MS}) of
                     {ok, Made} -> Made;
                     Refused -> throw({failed, erx_bench_hist:reason("erx_domain:create answered", Refused)})
                 end,
        Ticks = erlang:monotonic_time() - Start,
        Watch = erlang:monitor(process, erx_domain:pid(Domain)),
        ok = erx_domain:stop(Domain, shutdown),
        receive
            {'DOWN', Watch, process, _, {domain_down, _, stopped}} -> Ticks;
            {'DOWN', Watch, process, _, Down} -> throw({failed, erx_bench_hist:reason("the domain ended", Down)})
        after ?NODE_MS -> throw({failed, <<"the domain did not stop">>})
        end
    end.

%% A stock node booted to the end of Boot, as a fun from the sample's number to its ticks.
node(Boot, Schedulers, #{erl := Erl}) ->
    Eval = "io:put_chars(<<\"" ++ binary_to_list(?NODE_READY) ++ "\\n\">>), io:get_line(''), halt(0).",
    Args = ["+S", integer_to_list(Schedulers), "-boot", Boot, "-noshell", "-eval", Eval],
    fun(_N) ->
        Start = erlang:monotonic_time(),
        Port = open_port({spawn_executable, Erl}, [{args, Args}, {line, ?LINE_BYTES}, binary, exit_status, use_stdio]),
        ok = ready(Port),
        Ticks = erlang:monotonic_time() - Start,
        true = port_command(Port, <<"\n">>),
        ok = exited(Port),
        Ticks
    end.

ready(Port) ->
    receive
        {Port, {data, {eol, ?NODE_READY}}} -> ok;
        {Port, {data, _Other}} -> ready(Port);
        {Port, {exit_status, Status}} ->
            throw({failed, erx_bench_hist:reason("the node exited before its ready line", Status)})
    after ?NODE_MS ->
        ended(Port),
        throw({failed, <<"the node printed no ready line">>})
    end.

exited(Port) ->
    receive
        {Port, {data, _}} -> exited(Port);
        {Port, {exit_status, 0}} -> ok;
        {Port, {exit_status, Status}} -> throw({failed, erx_bench_hist:reason("the node exited", Status)})
    after ?NODE_MS ->
        ended(Port),
        throw({failed, <<"the node did not halt">>})
    end.

%% A node past its deadline is killed, not only let go: port_close/1 leaves the OS
%% process running, and it would load every later cell.
ended(Port) ->
    case erlang:port_info(Port, os_pid) of
        {os_pid, Pid} -> _ = os:cmd("kill -KILL " ++ integer_to_list(Pid));
        undefined -> ok
    end,
    port_close(Port).

ok(ok, _Text) -> ok;
ok({ok, Value}, _Text) -> Value;
ok(Answer, Text) -> throw({failed, erx_bench_hist:reason(Text, Answer)}).

time(Timed) ->
    Start = erlang:monotonic_time(),
    _ = Timed(),
    erlang:monotonic_time() - Start.

summary(#{operation := Operation, parameters := Parameters}, #{benchmark := Benchmark}, Clock, {Status, Why, Taken}) ->
    Said = case Why of
               <<>> -> #{};
               _ -> #{reason => Why}
           end,
    Conditions = #{load => <<"idle">>, placement => <<"runtime">>, clock => maps:get(clock, Clock),
                   batch => 1, parameters => Parameters},
    Fields = #{benchmark => Benchmark, operation => Operation, conditions => Conditions,
               frequency_hz => maps:get(frequency_hz, Clock), status => atom_to_binary(Status),
               counts => #{lost => 0, early => 0, missed => 0}, raw => Taken},
    erx_bench_hist:cell(maps:merge(Fields, Said), Taken).
