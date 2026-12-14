# frozen_string_literal: true

require 'minitest/autorun'
require 'digest'
require 'json'
require 'open3'
require 'openssl'
require 'rbconfig'
require 'tmpdir'
require_relative '../../tools/lib/erx/fsimg'
require_relative '../../tools/lib/erx/netboot'
require_relative '../../tools/lib/erx/runner'

# Netboot's HTTP form (Erx::Netboot.prepare, point and stage_http; Erx::NetbootEntry): a
# queue holds each distinct set once and an entry per boot, each boot.img a FAT32 of its
# set's files whose cmdline.txt ends in the entry's boot name, signed with a key made
# here for the test, and a walk's way back is an empty entry, whatever the link names.
class NetbootHttpTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  FSIMG = Erx::Fsimg.locate(root: ROOT)
  NAMES = %w[0123456789abcdef0123456789abcdef fedcba9876543210fedcba9876543210 00112233445566778899aabbccddeeff].freeze

  def setup
    @scratch = Dir.mktmpdir('erx-netboot-http-test-')
    @root = File.join(@scratch, 'http')
    @key = File.join(@scratch, 'keys', 'private.pem')
    Dir.mkdir(File.dirname(@key), 0o700)
    @rsa = OpenSSL::PKey::RSA.new(2048)
    File.write(@key, @rsa.to_pem, perm: 0o600)
    @runner = Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
  end

  def teardown
    FileUtils.chmod_R(0o755, @scratch)
    FileUtils.rm_rf(@scratch)
  end

  def test_a_queue_holds_each_set_once_and_signed_entries_and_leaves_the_found_target_alone
    stage = Erx::Netboot.stage_http(medium: medium('a', cmdline: 'erx.hostlink=1'), root: @root, key: @key, **tools)
    found = Erx::Netboot.found(@root)
    assert_equal File.realpath(stage.directory), found.target
    before = digests(found.target)
    sets = [set('a', cmdline: 'erx.hostlink=1'), set('b'), set('a', cmdline: 'erx.hostlink=1')]
    queue = Erx::Netboot.prepare(root: @root, sets: sets, names: NAMES, key: @key, way_back: true, **tools)

    assert_equal %w[1 2], Dir.children(File.join(queue, 'sets')).sort, 'each distinct set is copied once'
    assert_equal %w[1 2 3 4 sets], Dir.children(queue).sort
    { 1 => ['a', "erx.hostlink=1 erx.arg=-erx_bench_boot erx.arg=#{NAMES[0]}"], 2 => ['b', "erx.arg=-erx_bench_boot erx.arg=#{NAMES[1]}"],
      3 => ['a', "erx.hostlink=1 erx.arg=-erx_bench_boot erx.arg=#{NAMES[2]}"] }.each do |number, (tag, cmdline)|
      entry = File.join(queue, number.to_s)
      assert_equal files(tag).merge('cmdline.txt' => cmdline), image_files(File.join(entry, 'boot.img'), files(tag).keys + ['cmdline.txt'])
      assert_signed entry
    end

    Erx::Netboot.point(root: @root, target: queue)
    assert_equal File.realpath(queue), File.realpath(@root)
    Erx::Netboot.point(root: @root, target: found.target)
    assert_equal [found.target, before], [File.realpath(@root), digests(found.target)]
  end

  # A run withdraws its queue however it ends: the link first, while it names the queue.
  def test_withdrawing_removes_the_link_naming_the_queue_and_then_the_queue
    queue = queue_dir('a')
    withdrawn = withdrawing(queue) do
      Erx::Netboot.point(root: @root, target: queue)
      :walked
    end
    assert_equal [:walked, true, nil, false, false],
                 [withdrawn.check!, withdrawn.link_removed, withdrawn.failure, File.symlink?(@root), File.exist?(queue)]
  end

  # An interruption at once after point still removes the link with the queue: no link is
  # left naming a removed queue.
  def test_an_interrupted_run_leaves_no_link_to_a_removed_queue
    queue = queue_dir('a')
    assert_raises(Interrupt) do
      withdrawing(queue) do
        Erx::Netboot.point(root: @root, target: queue)
        raise Interrupt
      end
    end
    assert_equal [false, false], [File.symlink?(@root), File.exist?(queue)]
  end

  def test_a_link_naming_another_runs_queue_is_left_alone
    other = queue_dir('other')
    queue = queue_dir('a')
    Erx::Netboot.point(root: @root, target: other)
    withdrawn = withdrawing(queue) { nil }
    assert_equal [false, File.realpath(other), false], [withdrawn.link_removed, File.realpath(@root), File.exist?(queue)]
  end

  # The run keeps its walk first; check! then raises the failed removal.
  def test_a_failed_removal_raises_a_withdrawal_and_keeps_the_queue_the_link_names
    queue = queue_dir('a')
    withdrawn = withdrawing(queue) do
      Erx::Netboot.point(root: @root, target: queue)
      File.chmod(0o555, @scratch)
      :walked
    end
    assert_equal [:walked, false], [withdrawn.value, withdrawn.link_removed]
    error = assert_raises(Erx::Netboot::Withdrawal) { withdrawn.check! }
    assert_match(/finish with: rm #{Regexp.escape(@root)} && rm -r #{Regexp.escape(queue)}\z/, error.message)
    assert_equal File.realpath(queue), File.realpath(@root)
  end

  def test_a_queue_that_cannot_be_removed_after_its_link_is_said_alone
    queue = queue_dir('a')
    Dir.mkdir(File.join(queue, '1'))
    withdrawn = withdrawing(queue) do
      Erx::Netboot.point(root: @root, target: queue)
      File.chmod(0o555, queue)
    end
    assert_equal [true, false], [withdrawn.link_removed, File.symlink?(@root)]
    assert_match(/finish with: rm -r #{Regexp.escape(queue)}\z/, withdrawn.failure.message)
  end

  def test_a_failed_removal_does_not_hide_the_runs_own_failure
    queue = queue_dir('a')
    said = []
    error = assert_raises(RuntimeError) do
      Erx::Netboot.withdrawing(root: @root, queue: queue, out: said.method(:push)) do
        Erx::Netboot.point(root: @root, target: queue)
        File.chmod(0o555, @scratch)
        raise 'the walk failed'
      end
    end
    assert_equal 'the walk failed', error.message
    assert_equal 1, said.size
    assert_match(/\Anetboot: the queue could not be withdrawn .*finish with: rm /, said.first)
  end

  # The link names whatever was staged last, not what the board runs, so a walk's way back
  # never serves the found target's pair: the board falls back to its card.
  def test_a_walks_way_back_is_empty_even_when_the_found_target_holds_a_pair
    Erx::Netboot.stage_http(medium: medium('a'), root: @root, key: @key, **tools)
    queue = Erx::Netboot.prepare(root: @root, sets: [set('b')], names: NAMES.take(1), key: @key, way_back: true, **tools)
    assert_equal %w[1 2 sets], Dir.children(queue).sort
    assert_empty Dir.children(File.join(queue, '2'))
  end

  def test_a_queue_without_a_way_back_ends_at_its_last_set
    queue = Erx::Netboot.prepare(root: @root, sets: [set('a')], names: NAMES.take(1), key: @key, **tools)
    assert_equal %w[1 sets], Dir.children(queue).sort
    refute File.exist?(@root), 'prepare does not touch the link'
  end

  def test_a_stage_serves_one_entry_and_removes_the_stale_queue
    first = Erx::Netboot.stage_http(medium: medium('a'), root: @root, key: @key, **tools)
    second = Erx::Netboot.stage_http(medium: medium('b'), root: @root, key: @key, **tools)
    refute File.exist?(first.directory)
    assert_equal %w[1 sets], Dir.children(second.directory).sort
    assert_match(/\Aerx\.arg=-erx_bench_boot erx\.arg=\h{32}\z/, image_files(File.join(@root, '1', 'boot.img'), ['cmdline.txt']).fetch('cmdline.txt'))
    assert_equal Digest::SHA256.hexdigest(files('b').fetch('kernel8.img')), second.kernel
  end

  # A set's command line with a line break would put the boot name on a line of its own.
  def test_a_set_command_line_with_a_line_break_is_refused
    error = assert_raises(Erx::Error) do
      Erx::Netboot.prepare(root: @root, sets: [set('n', cmdline: "erx.hostlink=1\n")], names: NAMES.take(1), key: @key, **tools)
    end
    assert_match(/cmdline.txt holds a line break/, error.message)
  end

  # A boot set laid out by BootPartition.write_set, such as a Linux reference image,
  # stages by the same command as a board's card, given its directory.
  def test_netboot_stages_a_set_given_its_directory
    output, status = netboot_set(foreign_set('linux'))
    assert status.success?, output
    entry = File.join(@root, '1')
    assert_equal %w[1 sets], Dir.children(@root).sort
    assert_equal files('linux').merge('cmdline.txt' => "console=ttyS0 -- ref erx.arg=-erx_bench_boot erx.arg=#{boot_name(entry)}"),
                 image_files(File.join(entry, 'boot.img'), files('linux').keys + ['cmdline.txt'])
    assert_signed entry
    assert_includes output, Digest::SHA256.hexdigest(files('linux').fetch('kernel8.img'))
    refute_includes output, 'PRIVATE KEY'
  end

  # A set with no build record, or a record of the wrong shape, is refused with a plain
  # error before the key is opened, and nothing is staged.
  def test_a_set_whose_record_is_missing_or_malformed_is_refused
    set = foreign_set('linux')
    record = File.join(set, 'boot.receipt.json')
    good = JSON.parse(File.read(record))
    no_list = /the build record holds no list of the boot partition's files/
    { nil => /netboot: no build record .*boot\.receipt\.json/, '[]' => no_list,
      '{}' => no_list, '{"components":"x"}' => no_list, '{"components":null}' => no_list,
      '{"components":{"a":1}}' => no_list, '{"components":[1]}' => no_list,
      JSON.generate(good.merge('source' => 5)) => /the build record's source is neither an object nor null/,
      JSON.generate(good.merge('components' => good['components'].reject { |c| c['path'] == 'boot/kernel8.img' })) =>
        /the build record lists no kernel8\.img/ }.each do |body, pattern|
      body ? File.write(record, body) : FileUtils.rm_f(record)
      assert_set_refused set, pattern
    end
  end

  # A set's files are read only from the set: a boot/ that links elsewhere, and a FIFO in
  # place of a file, are refused, not followed or waited on.
  def test_a_set_with_a_linked_directory_or_a_fifo_is_refused
    set = foreign_set('linux')
    boot = File.join(set, 'boot')
    File.rename(boot, File.join(@scratch, 'elsewhere'))
    File.symlink(File.join(@scratch, 'elsewhere'), boot)
    assert_set_refused set, /set-linux\/boot is not a directory of the set/
    File.unlink(boot)
    File.rename(File.join(@scratch, 'elsewhere'), boot)
    File.unlink(File.join(boot, 'config.txt'))
    File.mkfifo(File.join(boot, 'config.txt'))
    assert_set_refused set, %r{boot/config\.txt is not a regular file}
  end

  def test_the_key_is_taken_only_as_the_users_own_private_file
    File.chmod(0o640, @key)
    assert_refused(/grants permission to group or others/)
    File.chmod(0o600, @key)
    File.symlink(@key, File.join(@scratch, 'link.pem'))
    assert_refused(/is a symbolic link/, key: File.join(@scratch, 'link.pem'))
    assert_refused(/is not a regular file/, key: File.dirname(@key))
    File.write(@key, 'no key', perm: 0o600)
    assert_refused(/holds no RSA private key/)
    File.write(@key, OpenSSL::PKey::RSA.new(1024).to_pem, perm: 0o600)
    assert_refused(/is no RSA-2048 private key/)
  end

  private

  def tools = { runner: @runner, fsimg: FSIMG }

  def withdrawing(queue, &) = Erx::Netboot.withdrawing(root: @root, queue: queue, out: method(:flunk), &)

  # A directory beside the link, as prepare's queue is, named tag.
  def queue_dir(tag) = File.join(@scratch, "http.#{tag}").tap { |path| Dir.mkdir(path) }

  # The boot files of build tag: kernel8.img of several clusters, the firmware's, a
  # long name and an overlay, each its build's own.
  def files(tag)
    %w[start4.elf fixup4.dat config.txt bl31.bin bcm2711-rpi-4-b.dtb overlays/uart3.dtbo]
      .to_h { |name| [name, "#{name} of build #{tag}\n"] }
      .merge('kernel8.img' => Random.new(tag.ord).bytes(5000) + tag)
  end

  # A production image's directory for build tag, with cmdline.txt when cmdline is given.
  def medium(tag, cmdline: nil)
    directory = File.join(@scratch, "medium-#{tag}")
    return directory if File.directory?(directory)

    listed = write_boot(directory, files(tag).merge(cmdline ? { 'cmdline.txt' => cmdline } : {}))
    image = File.join(directory, 'sdcard.img')
    File.write(image, "card #{tag}")
    receipt = Erx::BootPartition.receipt({ 'source' => { 'commit' => 'c' * 40, 'dirty' => false } }, image: image,
                                         files: listed, pieces: {})
    File.write(File.join(directory, 'sdcard.img.receipt.json'), JSON.generate(receipt))
    directory
  end

  # Writes each of files, name to bytes, under directory's boot/, and returns each name's
  # SHA-256.
  def write_boot(directory, files)
    files.each do |name, bytes|
      path = File.join(directory, 'boot', name)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, bytes)
    end
    files.transform_values { |bytes| Digest::SHA256.hexdigest(bytes) }
  end

  def set(tag, cmdline: nil) = Erx::Netboot.boot_set(medium(tag, cmdline: cmdline))

  # A boot set as BootPartition.write_set lays it out, boot/ and its build record beside
  # it, recording no erXos source, as a set built from another system's files does.
  def foreign_set(tag)
    directory = File.join(@scratch, "set-#{tag}")
    listed = write_boot(directory, files(tag).merge('cmdline.txt' => 'console=ttyS0 -- ref'))
    receipt = Erx::BootPartition.receipt({ 'source' => nil }, image: nil, files: listed, pieces: {})
    File.write(File.join(directory, 'boot.receipt.json'), JSON.generate(receipt))
    directory
  end

  # tools/erx netboot's HTTP form staging the set at directory, its output and status.
  def netboot_set(directory)
    Open3.capture2e(RbConfig.ruby, File.join(ROOT, 'tools/erx'), 'netboot', '--key', @key, '--http', @root,
                    '--set', directory, chdir: ROOT, stdin_data: '')
  end

  # The boot name entry's image carries, the last word of its cmdline.txt.
  def boot_name(entry) = image_files(File.join(entry, 'boot.img'), ['cmdline.txt']).fetch('cmdline.txt')[/\h{32}\z/]

  # Each of names as fsimg extracts it from image.
  def image_files(image, names)
    names.to_h do |name|
      output, status = Open3.capture2(FSIMG, 'x', '-O', '-f', image, name, stdin_data: '', binmode: true, err: File::NULL)
      assert status.success?, "fsimg could not extract #{name}"
      [name, output]
    end
  end

  def assert_signed(entry)
    image = File.binread(File.join(entry, 'boot.img'))
    digest, stamp, signature = File.read(File.join(entry, 'boot.sig')).lines.map(&:chomp)
    assert_equal Digest::SHA256.hexdigest(image), digest
    assert_match(/\Ats: \d+\z/, stamp)
    assert @rsa.public_key.verify('SHA256', [signature.delete_prefix('rsa2048: ')].pack('H*'), image), 'boot.sig verifies'
  end

  def digests(directory)
    Dir.glob('**/*', base: directory).reject { |name| File.directory?(File.join(directory, name)) }
       .to_h { |name| [name, Digest::SHA256.file(File.join(directory, name)).hexdigest] }
  end

  # tools/erx netboot refuses the set at directory with a message matching pattern, as a
  # plain error, and leaves no link and no queue.
  def assert_set_refused(directory, pattern)
    output, status = netboot_set(directory)
    refute status.success?, output
    assert_match pattern, output
    refute_match(/\.rb:\d+:in /, output, 'the refusal is a plain error, not a backtrace')
    refute File.exist?(@root), 'nothing is staged'
    assert_empty Dir.children(@scratch).grep(/\Ahttp\.\h{16}\z/), 'no queue is left'
  end

  def assert_refused(pattern, key: @key)
    error = assert_raises(Erx::Error) { Erx::Netboot.prepare(root: @root, sets: [set('a')], names: NAMES.take(1), key: key, **tools) }
    assert_match pattern, error.message
    refute_includes error.message, 'PRIVATE KEY'
    assert_empty Dir.children(@scratch).grep(/\Ahttp\./), 'no queue is left'
  end
end
