# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'

# erx_program:start/1's startup message builder (otp/erts/preloaded/src/erx_program.erl),
# run on stock's emulator (ERX_ERL and ERX_ERLC) with the generated grammar
# erx_prog_grammar. start/1 builds the message before it opens the port, so every refusal
# here comes back before any driver is named; a spec it accepts goes on to open_port,
# which stock refuses with badarg, since it has no erx_program driver. The E2BIG bounds
# are exact (docs/design-abi.md, "Program protocol"): one argument of prog_args_max bytes
# is within its own maximum but past the args total by its NUL, and one byte less is not;
# a message whose frame, with every capability value at its longest encoding, is
# prog_frame_max bytes reaches the driver, and one a byte longer does not. The module is
# compiled with export_all, so AtBound can size that frame with erx_program:message/4.
class ErxProgramStartTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  GRAMMAR = File.join(ROOT, 'build/gen/otp/erts/preloaded/src/erx_prog_grammar.erl')
  MODULE = File.join(ROOT, 'otp/erts/preloaded/src/erx_program.erl')
  LIMITS = File.foreach(File.join(ROOT, 'abi/protocols/prog.txt')).filter_map do |line|
    line.match(/\Alimit (\w+) u32 (\d+)$/)&.captures
  end.to_h.transform_values { |value| Integer(value, 10) }.freeze
  ARGS_MAX = LIMITS.fetch('prog_args_max')
  FRAME_MAX = LIMITS.fetch('prog_frame_max')
  # The pages of the buffer place, prog_mem_bytes over page_size (abi/protocols/prog.txt).
  MEM_PAGES = Integer(File.read(File.join(ROOT, 'abi/protocols/prog.txt'))[/^limit prog_mem_bytes u64 (\d+)$/, 1], 10) /
              Integer(File.read(File.join(ROOT, 'abi/erx_abi.txt'))[/^limit page_size u32 (\d+)$/, 1], 10)

  # An fds of one pipe hand-off numbered number, a write end whose descriptor names its two
  # copies as ring and rpage (docs/design-pipes.md, "Hand-offs"), as descriptor 3; with buffer,
  # a window's buffer as descriptor 4 comes first, which the message lists after it.
  def self.hand_entry(number, ring: '{hand, 1}', rpage: '{hand, 2}', size: 65_536, buffer: false)
    "Base#{'#'}{fds => [#{buffer ? '{4, {mem, 5, 1}}, ' : ''}{3, {pipe_hand, #{number}, {pipe, write, {1, 1}, " \
      "#{'#'}{wend => 1, ring => #{ring}, rpage => #{rpage}, size => #{size}, readers => []}}}}]}"
  end

  # Each case: a spec, an Erlang expression over Base (the spec every case starts from) and
  # AtBound, and what start/1 must print for it.
  CASES = {
    'one argument past the total by its NUL' => ["Base#{'#'}{argv => [binary:copy(<<\"a\">>, #{ARGS_MAX})]}", '{error,e2big}'],
    'one argument at the total with its NUL' => ["Base#{'#'}{argv => [binary:copy(<<\"a\">>, #{ARGS_MAX - 1})]}", 'driver'],
    'an environment past the total' => ["Base#{'#'}{env => [<<\"A=\", (binary:copy(<<\"b\">>, #{ARGS_MAX}))/binary>>]}",
                                        '{error,e2big}'],
    'a relative working directory' => ["Base#{'#'}{cwd => <<\"home\">>}", '{error,einval}'],
    'an unknown signal' => ["Base#{'#'}{sigmask => [nosuchsignal]}", '{error,einval}'],
    'a missing argv' => ['maps:remove(argv, Base)', '{error,einval}'],
    # The message's uid is the principal's number, never absent and never 0 (docs/design-programs.md).
    'a missing uid' => ['maps:remove(uid, Base)', '{error,einval}'],
    'a uid of 0' => ["Base#{'#'}{uid => 0}", '{error,einval}'],
    "a window's buffer" => ["Base#{'#'}{fds => [{3, {mem, 5, 1}}]}", 'driver'],
    'a buffer of the most pages' => ["Base#{'#'}{fds => [{3, {mem, 16#ffffffffffffffff, #{MEM_PAGES}}}]}", 'driver'],
    'a buffer past the most pages' => ["Base#{'#'}{fds => [{3, {mem, 5, #{MEM_PAGES + 1}}}]}", 'badarg'],
    'a buffer of no pages' => ["Base#{'#'}{fds => [{3, {mem, 5, 0}}]}", 'badarg'],
    'a lease of 0' => ["Base#{'#'}{fds => [{3, {mem, 0, 1}}]}", 'badarg'],
    'a lease past 64 bits' => ["Base#{'#'}{fds => [{3, {mem, 16#10000000000000000, 1}}]}", 'badarg'],
    'a buffer past the descriptors' => ["Base#{'#'}{fds => [{1024, {mem, 5, 1}}]}", 'badarg'],
    'two buffers' => ["Base#{'#'}{fds => [{3, {mem, 5, 1}}, {4, {mem, 6, 1}}]}", 'badarg'],
    'a buffer beside a descriptor' => ["Base#{'#'}{fds => [{0, {socket, 1}}, {3, {mem, 5, 1}}]}", 'badarg'],
    'a descriptor that is no hand-off' => ["Base#{'#'}{fds => [{0, {socket, 1}}]}", 'badarg'],
    'descriptors that name no capability' =>
      ["Base#{'#'}{fds => [{0, {file, 0, read}}, {1, {dir, 1}}, {2, {dup, 0}}, {3, null}]}", 'driver'],
    'a pipe hand-off' => [hand_entry(7), 'driver'],
    'a hand-off numbered 0' => [hand_entry(0), 'badarg'],
    'a hand-off numbered past 64 bits' => [hand_entry(2**64), 'badarg'],
    'a hand-off copy named twice' => [hand_entry(7, rpage: '{hand, 1}'), 'badarg'],
    'a hand-off copy skipped' => [hand_entry(7, rpage: '{hand, 3}'), 'badarg'],
    'a hand-off descriptor the message refuses' => [hand_entry(7, size: 4096), '{error,einval}'],
    'a buffer beside a hand-off' => [hand_entry(7, buffer: true), 'driver'],
    # A term of 64 pairs, each holding the one below twice, is 64 tuples in memory and
    # names 2^64 {hand, 1}: the walk stops at its bound instead of visiting them.
    'a hand-off descriptor sharing past the walk' =>
      ["Base#{'#'}{fds => [{3, {pipe_hand, 7, lists:foldl(fun(_, T) -> {T, T} end, {hand, 1}, lists:seq(1, 64))}}]}",
       'badarg'],
    # A {hand, _} that is no place is refused before the driver, never met by the fill.
    'a {hand, _} that is no place' => [hand_entry(7).sub('readers => []', 'readers => [{hand, 0}]'), 'badarg'],
    'more fds than a program has' =>
      ["Base#{'#'}{fds => [{N, {pipe_hand, 7, {hand, 1}}} || N <- lists:seq(0, #{LIMITS.fetch('prog_fds_max')})]}",
       'badarg'],
    'slots past the data area' => ["Base#{'#'}{slots => 17}", '{error,einval}'],
    'a message at the frame bound' => ['AtBound(0)', 'driver'],
    'a message a byte past the frame bound' => ['AtBound(1)', '{error,e2big}'],
    'the base spec' => ['Base', 'driver'],
    # A core open handed on is {core_share, Label, Number}, Label never 0 and the pair
    # 64-bit words; the label-less form is the handler's alone and never reaches here.
    'a core share' => ["Base#{'#'}{fds => [{3, {core_share, 9, 1 bsl 32 bor 5}}]}", 'driver'],
    'a core share of no label' => ["Base#{'#'}{fds => [{3, {core_share, 0, 1 bsl 32 bor 5}}]}", 'badarg'],
    'a core share without its label' => ["Base#{'#'}{fds => [{3, {core_share, 1 bsl 32 bor 5}}]}", 'badarg']
  }.freeze

  BASE = '#{image => <<"bin/args">>, pid => 5, ppid => 1, pgid => 5, argv => [<<"args">>], env => [], ' \
         'cwd => <<"/">>, spawn => false, sigmask => [], sigignore => [], umask => 8#022, uid => 1}'

  # AtBound(Over): Base with argv grown until its frame, with the data area's and the file
  # gate's values at their longest encodings, as start/1 checks them, is Over bytes past
  # prog_frame_max. Empty arguments, five bytes of frame for one of the args total each, take
  # it past the total's reach; the last argument pads it, adding its length and five bytes. The 4 slots stand for any slot
  # count, which all encode alike, so the frame is the one start/1 checks.
  AT_BOUND = <<~ERLANG
    AtBound = fun(Over) ->
                  Argv = [<<"args">> | lists:duplicate(30000, <<>>)],
                  Filled = Base\#{argv => Argv},
                  {ok, Frame} = erx_prog_grammar:build_start(erx_program:message(Filled, {16#ffffffffffffffff, 16#fffffffffffffffe}, 4, {none, [], []})),
                  Pad = #{FRAME_MAX} + Over - byte_size(term_to_binary(Frame)) - 5,
                  Filled\#{argv => Argv ++ [binary:copy(<<"a">>, Pad)]}
              end,
  ERLANG

  def test_the_builder_refuses_before_the_port_opens
    Dir.mktmpdir('erx-program-start-') do |dir|
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '+export_all', '+nowarn_export_all',
                                       '-I', File.join(ROOT, 'build/gen/erlang/apps/erx/include'), '-o', dir,
                                       GRAMMAR, MODULE, stdin_data: '')
      assert status.success?, output
      got = CASES.to_h { |name, (expression, _)| [name, answer(dir, expression)] }
      want = CASES.transform_values(&:last)
      assert_equal want, got
    end
  end

  # The access bits of abi/protocols/file.txt's file_access_mode, as READ and WRITE.
  ACCESS_BITS = File.read(File.join(ROOT, 'abi/protocols/file.txt'))[/^flags file_access_mode u32\n((?:  bit .*\n)+)/, 1]
                    .scan(/bit (\w+) (\d+)/).to_h { |name, bit| [name.upcase, 1 << Integer(bit, 10)] }
                    .slice('READ', 'WRITE').freeze

  # STARTED's answer for each core share, the new open's generation and row and the
  # description's access bits (erx_file_thread_share), read as {N, Index, Generation,
  # Access}: each access as its bits say and no wider, and bits that name none, or a
  # short or long answer, refused.
  SHARED = <<~ERLANG
    R = fun(Bits) -> erx_program:shared([{3, 9, 1}], <<7:32, 5:32, Bits:32>>) end,
    io:format("~0p~n", [[R(READ), R(WRITE), R(READ bor WRITE), R(0), R(4),
                         erx_program:shared([{3, 9, 1}], <<7:32, 5:32>>),
                         erx_program:shared([], <<0:32>>)]]),
    halt().
  ERLANG
  SHARED_WANT = '[{ok,[{3,5,7,read}]},{ok,[{3,5,7,write}]},{ok,[{3,5,7,read_write}]},error,error,error,error]'
  # A seeded fault in the mapping SHARED checks: the text it replaces and its replacement.
  SHARED_SEEDS = {
    'a read share answered as read and write' =>
      ['access(?ERX_FILE_ACCESS_MODE_READ) -> read;', 'access(?ERX_FILE_ACCESS_MODE_READ) -> read_write;']
  }.freeze

  def test_a_share_answers_its_access_and_no_more
    assert_equal SHARED_WANT, shared_answer(File.read(MODULE))
    SHARED_SEEDS.each do |name, (original, replacement)|
      source = File.read(MODULE)
      assert source.include?(original), "seed #{name}: its text is gone"
      refute_equal SHARED_WANT, shared_answer(source.sub(original, replacement)), "seed #{name} not caught"
    end
  end

  private

  # What SHARED prints with erx_program built from source.
  def shared_answer(source)
    Dir.mktmpdir('erx-program-shared-') do |dir|
      File.write(File.join(dir, 'erx_program.erl'), source)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '+export_all', '+nowarn_export_all',
                                       '-I', File.join(ROOT, 'build/gen/erlang/apps/erx/include'), '-o', dir,
                                       GRAMMAR, File.join(dir, 'erx_program.erl'), stdin_data: '')
      assert status.success?, output
      bits = ACCESS_BITS.map { |name, value| "#{name} = #{value}" }.join(', ')
      erlang = "#{bits},\n#{SHARED}"
      output, status = Open3.capture2e('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', dir,
                                       '-eval', erlang, stdin_data: '')
      assert status.success?, output
      output.lines.last.to_s.chomp
    end
  end

  # What start/1 answers for the spec expression: its result, 'badarg' for a badarg of
  # start/1 itself, or 'driver' for open_port's badarg, past the builder.
  def answer(dir, expression)
    erlang = <<~ERLANG
      Base = #{BASE},
      #{AT_BOUND}
      R = try erx_program:start(#{expression}) of
            Result -> io_lib:format("~0p", [Result])
          catch
            error:badarg:Stack ->
              case Stack of
                [{erlang, open_port, _, _} | _] -> "driver";
                [{erx_program, start, _, _} | _] -> "badarg";
                _ -> io_lib:format("~0p", [{badarg, hd(Stack)}])
              end;
            Class:Reason -> io_lib:format("~0p", [{Class, Reason}])
          end,
      io:format("~s~n", [R]),
      halt().
    ERLANG
    output, status = Open3.capture2e('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', dir,
                                     '-eval', erlang, stdin_data: '')
    assert status.success?, output
    output.lines.last.to_s.chomp
  end
end
