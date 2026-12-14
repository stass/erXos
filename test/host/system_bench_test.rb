# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../../tools/fuzz/bench_line'
require_relative '../../tools/lib/erx/board_record'
require_relative '../../tools/lib/erx/system_bench'
require_relative '../../tools/lib/erx/manifest'
require_relative '../../tools/lib/erx/production_image'
require_relative '../fixtures/manifest_context'

# The system set's host cases (docs/design-bench.md, "The system set's tests"): what a
# blk set asks, shared by the live walk's record and the import; a boot's details read
# only from its own naming lines; the plan generated from blk's declaration; and the
# refusal of a --set that is not a development test image.
class SystemBenchTest < Minitest::Test
  Fuzz = Erx::BenchLineFuzz
  FIRST, SECOND = Fuzz::BOARD_NAMES
  COMMIT = 'ab' * 20

  def setup
    @scratch = File.realpath(Dir.mktmpdir('erx-system-bench-'))
  end

  def teardown
    FileUtils.remove_entry(@scratch)
  end

  # Runs the block with module's function name answering as stand_in does, then puts the
  # function back.
  def replaced(module_, name, stand_in)
    original = module_.method(name)
    module_.singleton_class.send(:define_method, name) { |*args, **kwargs| stand_in.call(*args, **kwargs) }
    yield
  ensure
    module_.singleton_class.send(:define_method, name, original)
  end

  # Runs the block with Fiasco#build_for appending [:build_for, its platform's name] to
  # order, a log the caller's other stand-ins may also write, so no kernel build runs;
  # puts the method back after.
  def fiasco_builds(order)
    original = Erx::Fiasco.instance_method(:build_for)
    Erx::Fiasco.send(:define_method, :build_for) { |platform, **| order << [:build_for, platform.name] }
    yield
  ensure
    Erx::Fiasco.send(:define_method, :build_for, original)
  end

  def set_directory
    directory = File.join(@scratch, 'blk')
    FileUtils.mkdir_p(File.join(directory, 'boot'))
    line = "erx.trace=0 #{Erx::SystemBench.start_words.join(' ')}"
    File.write(File.join(directory, 'boot/cmdline.txt'), line)
    files = { 'kernel8.img' => '11' * 32, 'start4.elf' => '22' * 32, 'fixup4.dat' => '33' * 32,
              'cmdline.txt' => Digest::SHA256.hexdigest(line) }
    receipt = { 'version' => 1, 'kind' => 'assembled',
                'components' => files.map { |file, sha256| { 'path' => "boot/#{file}", 'sha256' => sha256 } },
                'source' => { 'commit' => COMMIT, 'dirty' => false },
                'inputs' => { 'platform' => 'raspi4b',
                              'firmware' => [{ 'id' => 'rpi-firmware-start4', 'filename' => 'start4.elf' },
                                             { 'id' => 'rpi-firmware-fixup4', 'filename' => 'fixup4.dat' }],
                              'bl31' => { 'compiler' => 'clang' } },
                'arm_clock_hz' => 1_500_000_000, 'total_mem_mib' => 1024 }
    path = File.join(directory, 'boot.receipt.json')
    File.write(path, JSON.generate(receipt))
    Erx::BoardFiles::BootSet.new(directory: directory, record_sha256: Digest::SHA256.file(path).hexdigest, root_flags: nil)
  end

  def queue(set)
    Erx::BoardFiles::Queue.new(
      benchmark: 'blk', date: '2026-11-28T00:15:00Z', sets: [set],
      entries: [FIRST, SECOND].each.with_index(1).map do |name, position|
        Erx::BoardFiles::Entry.new(position: position, name: name, set: 0, image_sha256: format('%064x', position))
      end
    )
  end

  def driver_line(clock_hz) = "#4 2.000000 debug space 5: erx_blk: SD card, high capacity, 62333952 sectors, 4-bit bus at #{clock_hz} Hz, cache off"

  # A blk boot as erx_bench_boot writes it, each line opened and ended by a newline, after
  # a prompt of root's session's shell that ends no line.
  def entry_lines(name, clock_hz)
    [*Fuzz::FIRMWARE_LINES, Fuzz.banner(**Fuzz::BENCH_BUILD), '% ', "erx: bench: boot #{name}", '',
     driver_line(clock_hz), '', "erx: bench: boot #{name} done", 'erx: end reset']
  end

  # Two blk boots, each with its own clock, then the return, whose system logs a start
  # line of a third.
  def log = Fuzz.board_log([*entry_lines(FIRST, 50_000_000), *entry_lines(SECOND, 25_000_000),
                            *Fuzz::FIRMWARE_LINES, Fuzz.banner(**Fuzz::CARD), driver_line(41_666_666)])

  def walk = Erx::BoardFiles::Walk.new(outcomes: %w[ended ended], ending: 'returned', link_removed: true,
                                       returned: Erx::BoardFiles::Returned.new(status: 'unknown'))

  def recorded(walk)
    Erx::BoardRecord.recorded(log, queue: queue(set_directory), walk: walk, readings: { 'before' => nil, 'after' => nil },
                                   started_by: 'manual')
  end

  def test_a_blk_set_asks_blks_cells_with_no_pair
    set = Erx::BoardRecord.set(set_directory, benchmark: 'blk')
    assert_equal Erx::BlkBench.asked, set.asked
    assert_empty set.asked.pairs
    assert_equal Erx::BlkBench.asked.cells.size, set.asked.find('blk').cells.size
  end

  def test_the_walks_record_and_the_import_of_its_log_hold_the_same_cells
    live, imported = [walk, nil].map { |given| recorded(given).first.record.boots.map(&:cells) }
    assert_equal live, imported
    assert(live.flatten.all? { |cell| cell.operation.start_with?('seq-', 'rand-') })
  end

  # Seeded: the erXos branch sent through NativeBench.asked finds no native landing for
  # blk, and the record is refused.
  def test_a_blk_set_sent_through_the_native_cells_is_refused
    replaced(Erx::SystemBench, :declared?, ->(_name) { false }) do
      assert_raises(KeyError, Erx::Error) { Erx::BoardRecord.set(set_directory, benchmark: 'blk') }
    end
  end

  def test_each_boots_details_carry_its_own_boots_driver_line
    boots = recorded(walk).first.record.boots
    assert_equal [50_000_000, 25_000_000], boots.map { |boot| boot.details.fetch('driver').fetch('clock_hz') }
  end

  # Seeded: the driver read from the boot's whole slice gives the second boot the return's
  # clock, which is why the details read only the boot's own bytes.
  def test_the_driver_read_from_a_boots_whole_slice_takes_the_returns_line
    read = Erx::BoardLog.read(log, queue: queue(set_directory), asked: [Erx::BlkBench.asked], walk: walk)
    assert_equal 41_666_666, Erx::BlkBench.details(read.boots.last.log).fetch('driver').fetch('clock_hz')
    assert_equal 25_000_000, Erx::BlkBench.details(read.boots.last.own).fetch('driver').fetch('clock_hz')
  end

  def test_the_plan_carries_blks_arguments_its_guests_and_its_deadline
    source = Erx::SystemBench.plan_source('blk', artifacts: {}, manifest: '')
    assert_includes source, "-module(erx_bench_plan)."
    assert_includes source, "arguments => [{erx_blk_bench, #{Erx::BlkBench.arguments(Erx::BlkBench.asked)}}]"
    assert_includes source, 'guests => [erx_bench_hist, erx_blk_bench]'
    assert_includes source, "node => 'storage@erxos'"
    assert_includes source, 'application => erx_storage,'
    assert_includes source, 'log_filters => [<<"erx_blk: ">>],'
    assert_includes source, "deadline_ms => #{Erx::BlkBench::ERPC_SECONDS * 1000}"
    assert(source.ascii_only?)
    assert_equal %w[erx.arg=-pa erx.arg=/test/bench erx.arg=-run erx.arg=erx_bench_boot erx.arg=main], Erx::SystemBench.start_words
  end

  # erl-start's plan (docs/design-bench.md, "The plan's indexes"): its writer, given the
  # map the pack resolves for an archive whose added entries include a domain test file,
  # writes the start domain's runtime and release as their entries in the archive's
  # sorted paths, and the plan compiles to the system node's data.
  def test_erl_starts_plan_takes_its_indexes_from_the_archives_own_map
    plan = start_plan(start_entries)
    assert_start_indexes(plan, start_entries.map { |entry| entry.fetch('path') })
    assert_equal "[true,erx_domain,[],[erx_bench_hist,erx_erl_bench]]",
                 planned_data(plan, 'begin P = erx_bench_plan:plan(), [maps:get(node, P) =:= node() | ' \
                                    '[maps:get(K, P) || K <- [application, log_filters, guests]]] end')
  end

  # Seeded: the map resolved before the image's added entries join the paths, so the
  # domain test file is not counted and every index after it is one short. erl-start's own
  # added entries lie in the system release, after every index its plan reads; the seed
  # guards the join for any set whose added entries reach the domain release.
  def test_a_map_resolved_without_the_added_entries_shifts_the_runtimes_index
    added = start_entries.select { |entry| entry.fetch('path').include?('/test/') }
    plan = start_plan(start_entries - added)
    assert_raises(Minitest::Assertion) { assert_start_indexes(plan, start_entries.map { |entry| entry.fetch('path') }) }
  end

  def test_a_set_that_is_not_a_development_test_image_is_refused
    codec = Erx::ABI::Codec.new(Erx::ABI::Generator.plan(root: File.expand_path('../..', __dir__)).schema)
    development = codec.member('pack_flags', 'development')
    test_code = codec.member('pack_flags', 'test_code')
    [0, development, test_code].each do |flags|
      replaced(Erx::BootFile, :archive_header, ->(**) { { 'flags' => flags } }) do
        error = assert_raises(Erx::Error) { Erx::SystemBench.check_set(@scratch, codec: codec) }
        assert_match(/#{Regexp.escape(Erx::SystemBench::REFUSED)}/, error.message)
      end
    end
    replaced(Erx::BootFile, :archive_header, ->(**) { { 'flags' => development | test_code } }) do
      Erx::SystemBench.check_set(@scratch, codec: codec)
    end
  end

  ROOT = File.expand_path('../..', __dir__)

  # An archive's entries: the root, the domain runtime, the domain release with erl-start's
  # boot script, and the added entries, a domain test file and the system set's plan.
  def start_entries
    codec = Erx::ABI::Codec.new(Erx::ABI::Generator.plan(root: ROOT).schema)
    added = [Erx::ReleaseFiles.test_file('/test/bench/erx_erl_bench.beam', system: false, codec: codec),
             Erx::ReleaseFiles.test_file('/test/bench/erx_bench_plan.beam', system: true, codec: codec)]
    [*%w[system/root runtimes/emu domains/erxos/bin/erx_bench_start.boot domains/erxos/lib/kernel/ebin/kernel.app]
      .map { |entry_path| { 'path' => entry_path } }, *added.map { |row| row.slice('path') }]
  end

  # The plan erl-start's writer would compile, given the map the pack resolves for entries.
  def start_plan(entries)
    platform = Erx::Platform.load(root: ROOT, name: 'raspi4b')
    manifest = Erx::SystemBench.declared('erl-start').manifest.call(Erx::ProductionImage::Machine.development(platform).test_manifest(ROOT))
    codec = Erx::ABI::Codec.new(Erx::ABI::Generator.plan(root: ROOT).schema)
    artifacts = Erx::ProductionImage.resolve(entries, manifest_path: codec.fixed_bytes('system_manifest_path'), images: {},
                                                      boots: [Erx::ErlBench::START_BOOT], apps: Erx::ImageApps.none)
    Erx::SystemBench.plan_source('erl-start', artifacts: artifacts, manifest: manifest)
  end

  # The start spec's runtime and release are the runtime's entry and the domain release's
  # run in paths as the pack sorts them, with the manifest and the notices.
  def assert_start_indexes(plan, paths)
    codec = Erx::ABI::Codec.new(Erx::ABI::Generator.plan(root: ROOT).schema)
    sorted = [*paths, codec.fixed_bytes('system_manifest_path'), Erx::ProductionImage::NOTICES_PATH].map(&:b).sort
    domain = sorted.each_index.select { |index| sorted[index].start_with?(Erx::ReleaseFiles::DOMAINS_PREFIX) }
    assert_includes plan, "runtime=>#{sorted.index(Erx::ProductionImage::DOMAIN_RUNTIME_PATH)}," \
                          "release=>#{domain.first},release_files=>#{domain.size},"
  end

  # What expression, over the compiled plan, prints with ~w, on stock OTP.
  def planned_data(plan, expression)
    Dir.mktmpdir('erx-system-plan') do |work|
      File.write(File.join(work, 'erx_bench_plan.erl'), plan)
      assert system(ENV.fetch('ERX_ERLC'), '+warnings_as_errors', '-o', work, File.join(work, 'erx_bench_plan.erl'), in: File::NULL)
      output, status = Open3.capture2('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                      "io:format(\"~w\", [#{expression}]), halt().", stdin_data: '')
      assert status.success?, output
      output
    end
  end

  # The set builds its image from the board's development test manifest
  # (ProductionImage::Machine#test_manifest, build_test_image's default), which the
  # manifest check admits on each board that boots a set: on raspi4b, whose manifest
  # starts ntpd's and bleuart's sessions, the start rows go with the templates.
  def test_the_manifest_check_admits_the_set_s_manifest_on_each_board
    root = File.expand_path('../..', __dir__)
    codec = Erx::ABI::Codec.new(Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: root)))
    %w[qemu-virt raspi4b].each do |board|
      platform = Erx::Platform.load(root: root, name: board)
      source = Erx::ProductionImage::Machine.development(platform).test_manifest(root)
      record = JSON.parse(File.read(File.join(root, "config/platforms/#{board}.json")))
      context = Erx::Manifest::Context.new(**ManifestContextFixture.manifest_arguments(codec, source).merge(platform: record))
      assert Erx::Manifest.admit(source: source, codec: codec, context: context, planner: ManifestContextFixture.accepting_planner), board
    end
  end

  def test_erl_starts_image_manifest_is_admitted_on_the_board
    codec = Erx::ABI::Codec.new(Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT)))
    platform = Erx::Platform.load(root: ROOT, name: 'raspi4b')
    source = Erx::SystemBench.declared('erl-start').manifest.call(Erx::ProductionImage::Machine.development(platform).test_manifest(ROOT))
    record = JSON.parse(File.read(File.join(ROOT, 'config/platforms/raspi4b.json')))
    context = Erx::Manifest::Context.new(**ManifestContextFixture.manifest_arguments(codec, source).merge(platform: record))
    assert Erx::Manifest.admit(source: source, codec: codec, context: context, planner: ManifestContextFixture.accepting_planner)
  end

  # A typed entry's steps (docs/design-bench.md, "The program rows on the board"): the
  # line typed and the words the judge holds the run to have one source.
  def test_a_typed_entrys_steps_and_asked_words_have_one_source
    name = Erx::BenchLineFuzz::BOARD_NAMES.first
    steps = Erx::SystemBench.steps('posix', cpus: 4, boot_name: name)
    assert_equal [Erx::SystemBench::Step.new(after: :session, line: "erx_peer_bench posix 4 #{name}\r")], steps
    asked = Erx::SystemBench.typed_asked('posix', cpus: 4, boot_name: name)
    assert_equal steps.first.line.chomp("\r").split.drop(1), asked.arguments
    assert_equal [[0, 3]], asked.pairs
    erl = Erx::SystemBench.steps('erl-rate', cpus: 4, boot_name: name).map { |step| [step.after, step.line] }
    assert_equal [[:session, "erl\r"], [:erlang, "erx_erl_bench:main([\"erl-rate\",\"#{name}\"]).\r"]], erl
    %w[posix erl erl-rate].each do |benchmark|
      Erx::SystemBench.steps(benchmark, cpus: 4, boot_name: name).each { |step| assert_operator step.line.bytesize, :<=, 71 }
    end
    [name.upcase, name[1..], "#{name} x", nil].each do |bad|
      assert_raises(Erx::Error) { Erx::SystemBench.steps('posix', cpus: 4, boot_name: bad) }
    end
    assert_raises(Erx::Error) { Erx::SystemBench.steps('blk', cpus: 4, boot_name: name) }
  end

  # The typed set's accelerator is one fact (docs/design-bench.md, "The program rows'
  # tests", the row for the typed set under QEMU): it chooses both the program's compiled run deadline and the laid run's
  # deadline, so a TCG walk gets TCG's factor on both and the board's walk the native one.
  def test_the_typed_sets_accelerator_sets_both_run_deadlines
    platform = Erx::Platform.load(root: File.expand_path('../..', __dir__), name: 'raspi4b')
    flags = {}
    build = lambda do |accel:, added:, **|
      flags[accel] = Erx::PosixBench.flags(accel: accel, benchmark: 'posix') if added == :added
      { built: Struct.new(:single).new('bootable') }
    end
    laid = fiasco_builds([]) do
      replaced(Erx::PosixBench, :build, build) do
        replaced(Erx::BootPartition, :lay_out_set, ->(**) { :set }) do
          %w[native tcg].to_h { |accel| [accel, typed_set(platform).call('posix', accel: accel)] }
        end
      end
    end
    assert_equal [300, 900], laid.values_at('native', 'tcg').map(&:deadline_seconds)
    laid.each { |accel, set| assert_includes flags.fetch(accel), "-DERX_PEER_RUN_DEADLINE_S=#{set.deadline_seconds}u" }
  end

  # A typed set's image boots the board's own first stage (Fiasco#first_stage_path), so
  # the set builds the kernel for its platform (Fiasco#build_for) before it builds the
  # image, as every system set does: on a fresh tree the raspi4b bootstrap exists only
  # after that build.
  def test_a_typed_set_builds_its_platforms_first_stage_before_its_image
    platform = Erx::Platform.load(root: File.expand_path('../..', __dir__), name: 'raspi4b')
    order = []
    build = lambda do |**|
      order << [:image]
      { built: Struct.new(:single).new('bootable') }
    end
    fiasco_builds(order) do
      replaced(Erx::PosixBench, :build, build) do
        replaced(Erx::BootPartition, :lay_out_set, ->(**) { :set }) { typed_set(platform).call('posix', accel: 'native') }
      end
    end
    assert_equal [[:build_for, 'raspi4b'], [:image]], order
  end

  # TypedSets under the scratch root whose added entry is a stand-in beam, so no compiler runs.
  def typed_set(platform)
    Erx::SystemBench::TypedSets.new(root: @scratch, platform: platform).tap do |sets|
      sets.define_singleton_method(:added_entries) do |code, _name|
        File.write(File.join(code, "#{Erx::SystemBench::STARTER}.beam"), 'beam')
        :added
      end
    end
  end

  # A typed Erlang run's line runs in root's session, whose / is the domain release
  # (docs/design-runtime.md, "The release file system is a view of a sorted list of
  # paths"), so the set carries the run's guests, plan and inputs there under GUEST_PATH,
  # with no system mark; only the starter, which the system domain runs, lies in the
  # system release.
  def test_a_typed_erlang_sets_guests_lie_in_root_sessions_release
    root = File.expand_path('../..', __dir__)
    sets = Erx::SystemBench::TypedSets.new(root: root, platform: Erx::Platform.load(root: root, name: 'raspi4b'))
    sets.define_singleton_method(:compile) do |directory, source|
      File.join(directory, "#{File.basename(source, '.erl')}.beam").tap { |beam| File.write(beam, 'beam') }
    end
    entries = sets.send(:added_entries, @scratch, 'wire').entries
    system_mark = Erx::ABI::Codec.new(Erx::ABI::Generator.plan(root: root).schema).member('entry_flags', 'system')
    starters, guests = entries.partition { |entry| entry.fetch('path').end_with?("/#{Erx::SystemBench::STARTER}.beam") }
    assert_equal [["system#{Erx::SystemBench::GUEST_PATH}/#{Erx::SystemBench::STARTER}.beam", system_mark]],
                 starters.map { |entry| entry.values_at('path', 'flags') }
    session = "#{Erx::ReleaseFiles::DOMAIN_PREFIX}#{Erx::SystemBench::GUEST_PATH.delete_prefix('/')}/"
    assert_equal [], guests.reject { |entry| entry.fetch('path').start_with?(session) && entry.fetch('flags').zero? }
    beams = [*Erx::WireBench::MODULES, Erx::SystemBench::PLAN].map { |name| "#{session}#{name}.beam" }
    assert_equal [], beams - guests.map { |entry| entry.fetch('path') }
    assert_equal Erx::WireBench.inputs.size, guests.size - beams.size
  end

  def test_a_typed_set_starts_only_the_announcement
    assert_equal %w[erx.arg=-pa erx.arg=/test/bench erx.arg=-run erx.arg=erx_bench_boot erx.arg=announce],
                 Erx::SystemBench.start_words(Erx::SystemBench::TYPED_START_WORDS)
  end
# The typed Erlang runs (docs/design-bench.md, "The program rows on the board"): erl
# and wire are typed, each run line calls its own module's main/1 with the words the
# judge holds its CLOCK line to, the wire run asks its three cells and is given its own
# deadline, and the generated plan compiles to the one guest list main/1 runs.
def test_the_typed_erlang_runs_type_their_modules_main_and_carry_their_plan
  name = Erx::BenchLineFuzz::BOARD_NAMES.first
  assert_equal %w[posix erl wire], Erx::SystemBench::TYPED
  wire = Erx::SystemBench.steps("wire", cpus: 4, boot_name: name).map { |step| [step.after, step.line] }
  assert_equal [[:session, "erl\r"], [:erlang, "erx_wire_bench:main([\"wire\",\"#{name}\"]).\r"]], wire
  asked = Erx::SystemBench.typed_asked("wire", cpus: 4, boot_name: name)
  assert_equal ["wire", name], asked.arguments
  assert_equal %w[stream-in stream-out httpd httpd], asked.benchmarks.first.cells.map(&:operation)
  assert_equal Erx::WireBench::RUN_SECONDS, Erx::SystemBench.typed_deadline("wire", accel: "native")
  assert_equal Erx::ErlBench::RUN_SECONDS, Erx::SystemBench.typed_deadline("erl", accel: "native")
  assert_equal 300, Erx::SystemBench.typed_deadline("posix", accel: "native")
  guests = planned("wire")
  assert_equal 1, guests.size
  assert_match(/\A\{erx_wire_bench,#\{.*interface => "genet0".*stream_port => 8780,.*window_ms => 1000.*\}\}\z/m, guests.first)
  assert_equal 2, planned("erl").size
end

# The plan's guest list for name, each guest printed by stock OTP after compiling the plan.
def planned(name)
  Dir.mktmpdir("erx-typed-plan") do |work|
    File.write(File.join(work, "erx_bench_plan.erl"), Erx::SystemBench.typed_plan_source(name))
    erlc = ENV.fetch("ERX_ERLC")
    assert system(erlc, "+warnings_as_errors", "-o", work, File.join(work, "erx_bench_plan.erl"), in: File::NULL)
    output, status = Open3.capture2(ENV.fetch("ERX_ERL"), "-noshell", "-pa", work, "-eval",
                                    "[io:format(\"~p~n\", [G]) || G <- maps:get(arguments, erx_bench_plan:plan())], halt().", stdin_data: "")
    assert status.success?, output
    output.split(/\n(?=\{)/).map { |guest| guest.gsub(/\s+/, " ").gsub(/\s*(=>)\s*/, " => ").strip }
  end
end

end
