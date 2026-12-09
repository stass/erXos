# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/block_device'

# The block driver's suite judges serial text and a disk image. These tests feed it
# fixture logs and images and boot nothing.
class BlockDeviceTest < Minitest::Test
  Device = Erx::BlockDevice
  Image = Erx::BlockImage
  # The RAM of the machine the suite boots on, which its banner reports.
  MEMORY_MIB = Erx::Platform.development(File.expand_path('../..', __dir__)).memory_mib

  # The test module prints through the system domain's standard output, which reaches the
  # console as debug log records of its space, so each of its lines is a record's text.
  def record(line, seq: 21) = "##{seq} 1.004463 debug space 0: #{line}\r\n"

  def good_log(lines = Device.expected_lines)
    records = lines.each_with_index.map { |line, index| record(line, seq: 21 + index) }
    "Hello\r\nerXos\r\n#13 0.846845 debug space 3: erx_blk: virtio-mmio version 2\r\n#{records.join}shell>\r\n"
  end

  def test_the_expected_lines_are_the_documented_sequence
    lines = Device.expected_lines
    assert_equal ['blk: transport version 2', 'blk: capacity 16 sectors'], lines.first(2)
    assert_equal 'blk: read sector 0 ok', lines[2]
    assert_equal 'blk: read sector 15 ok', lines[17]
    assert_equal 'blk: read sector 16 refused', lines[18]
    assert_equal ['blk: wrote sector 3', 'blk: wrote sector 7', 'blk: flushed'], lines[19, 3]
    assert_equal ['blk: control restart block ok', 'blk: control restart flux refused', 'blk: dev status ok',
                  'blk: dev ctl reset ok', 'blk: dev ctl bogus refused', 'blk: read sector 0 again ok',
                  'blk: done'], lines.last(7)
    assert_equal 29, lines.size
  end

  def test_a_good_log_has_no_difference_and_other_lines_are_ignored
    assert_nil Device.line_difference(good_log)
    assert_nil Device.line_difference(good_log.sub("Hello\r\n", "Hello\nblock: not ours\n"))
    assert_nil Device.line_difference(good_log.delete("\r"))
  end

  def test_lines_after_done_are_not_judged
    assert_nil Device.line_difference(good_log([*Device.expected_lines, 'blk: stray']))
  end

  def test_a_wrong_transport_version_or_no_driver_is_a_difference
    old = Device.expected_lines.map { |line| line.sub('transport version 2', 'transport version 1') }
    assert_equal 'driver line 1: expected "blk: transport version 2", got "blk: transport version 1"',
                 Device.line_difference(good_log(old))
    assert_match(/line 1: .*got "blk: no driver"/, Device.line_difference(good_log(['blk: no driver', 'blk: done'])))
  end

  # The test module reaches the guest only in a test image: the boot checks the banner's
  # test-image line, and the kernel command line starts the module from its directory.
  def test_the_boot_is_a_test_image_that_runs_the_test_module
    names = Device.checkpoints(memory_mib: MEMORY_MIB).map { |point| point.fetch(:name) }
    assert_includes names, Erx::Qemu::TEST_IMAGE_BANNER.fetch(:name)
    assert_equal 'erx.arg=-pa erx.arg=/test/blk erx.arg=-run erx.arg=erx_blk_check erx.arg=main', Device.command_line('hvf')
    assert_equal "#{Erx::ProductionImage::Run::COMMAND_LINES.fetch('tcg')} erx.arg=-pa", Device.command_line('tcg')[/\A\S+ \S+/]
    assert File.file?(File.expand_path("../../#{Device::GUEST_SOURCE}", __dir__))
  end

  def test_a_missing_line_names_the_first_difference
    missing = Device.expected_lines - ['blk: read sector 5 ok']
    assert_equal 'driver line 8: expected "blk: read sector 5 ok", got "blk: read sector 6 ok"', Device.line_difference(good_log(missing))
    assert_match(/line 29: expected "blk: done", got no line/, Device.line_difference(good_log(Device.expected_lines[0...-1])))
    assert_match(/line 1: expected .*, got no line/, Device.line_difference('nothing'))
  end

  def test_a_failure_line_an_extra_line_and_a_reordering_are_differences
    failed = Device.expected_lines.map { |line| line == 'blk: wrote sector 7' ? 'blk: wrote sector 7 failed' : line }
    assert_match(/line 21: .*got "blk: wrote sector 7 failed"/, Device.line_difference(good_log(failed)))
    swapped = Device.expected_lines.dup.tap { |lines| lines[3], lines[4] = lines[4], lines[3] }
    assert_match(/line 4: /, Device.line_difference(good_log(swapped)))
  end

  def test_guest_text_in_a_report_is_escaped_and_cut_short
    hostile = "blk: \e]0;owned\a\xff#{'x' * 500}"
    message = Device.line_difference(good_log([hostile]))
    assert_match(/\A[ -~]+\z/, message)
    refute_includes message, "\e"
    assert_includes message, '\\u{1b}'
    assert_operator message.bytesize, :<, 400
  end

  def test_the_checkpoints_end_on_the_last_driver_line
    last = Device.checkpoints(memory_mib: MEMORY_MIB).last
    assert_equal 'block-done', last.fetch(:name)
    assert_match last.fetch(:pattern), record('blk: done')
    assert_match last.fetch(:pattern), "#7 2.000000 debug space 0 dropped 3: blk: done\n"
    refute_match last.fetch(:pattern), record('blk: wrote sector 7')
  end

  # A record after the log dropped some, and a line ended by LF alone, are still driver lines.
  def test_a_dropped_count_or_a_bare_line_feed_keeps_a_driver_line
    log = good_log.sub('debug space 0: blk: read sector 3 ok', 'debug space 0 dropped 3: blk: read sector 3 ok')
    refute_equal good_log, log
    assert_nil Device.line_difference(log)
    assert_nil Device.line_difference(log.delete("\r"))
  end

  # A driver line is the text of a debug log record; a bare line of the same text is
  # not the test module's output and neither ends the guest nor counts as a line.
  def test_a_line_outside_a_debug_log_record_is_not_a_driver_line
    refute_match Device.checkpoints(memory_mib: MEMORY_MIB).last.fetch(:pattern), "blk: done\r\n"
    bare = "erXos\r\n#{Device.expected_lines.map { |line| "#{line}\r\n" }.join}"
    assert_match(/line 1: expected "blk: transport version 2", got no line/, Device.line_difference(bare))
  end

  # The command shell's prompt ends no line, so the driver's next record can follow it.
  def test_a_command_shell_prompt_may_open_a_driver_line
    pattern = Device.checkpoints(memory_mib: MEMORY_MIB).last.fetch(:pattern)
    assert_match pattern, "% #{record('blk: done')}"
    prompted = good_log.lines.map { |line| line.match?(/: blk: (?:done|read sector 4 ok)\r/) ? "% #{line}" : line }.join
    refute_equal good_log, prompted
    assert_nil Device.line_difference(prompted)
    failed = prompted.sub('blk: read sector 4 ok', 'blk: read sector 4 failed')
    assert_match(/line 7: .*got "blk: read sector 4 failed"/, Device.line_difference(failed))
    refute_match pattern, "%% #{record('blk: done')}"
  end

  def test_the_power_cut_lines_are_the_documented_sequence
    assert_equal ['blk: data unsynced written', 'blk: data synced 10000 bytes', 'blk: done'], Device.write_expected_lines
    synced, unsynced, done = Device.read_expected_lines
    # The digest the guest's erlang:md5/1 printed for its own content.
    assert_equal 'blk: data synced 10000 bytes md5 bbf1c77538f97ceeb1e03126edaa3594', synced
    assert_kind_of Regexp, unsynced
    assert_equal 'blk: done', done
    assert_equal 'erx.arg=-pa erx.arg=/test/blk erx.arg=-run erx.arg=erx_blk_check erx.arg=data_write',
                 Device.command_line('hvf', arguments: Device::WRITE_ARGUMENTS)
    assert_equal 'erx.arg=-pa erx.arg=/test/blk erx.arg=-run erx.arg=erx_blk_check erx.arg=data_read',
                 Device.command_line('hvf', arguments: Device::READ_ARGUMENTS)
  end

  def test_the_power_cut_content_is_the_guests
    content = Device.data_content(1)
    assert_equal 10_000, content.bytesize
    assert_equal [1, 2, 250, 0, 1], content.bytes.values_at(0, 1, 249, 250, 251)
  end

  # An unsynced file absent or cut short passes, and the outcome is read back for the
  # run's notes; bytes nobody wrote, a failure to read it, or a synced file that
  # differs do not pass.
  def test_any_unsynced_outcome_passes_and_is_reported
    synced = Device.read_expected_lines.first
    ['absent', '0 bytes prefix', '4096 bytes prefix'].each do |outcome|
      log = good_log([synced, "blk: data unsynced #{outcome}", 'blk: done'])
      assert_nil Device.line_difference(log, expected: Device.read_expected_lines), outcome
      assert_equal outcome, Device.unsynced_outcome(log)
    end
    other = good_log([synced, 'blk: data unsynced 10000 bytes other', 'blk: done'])
    assert_match(/line 2: .*got "blk: data unsynced 10000 bytes other"/, Device.line_difference(other, expected: Device.read_expected_lines))
    failed = good_log([synced, 'blk: data unsynced failed', 'blk: done'])
    assert_match(/line 2: expected a line matching .*, got "blk: data unsynced failed"/,
                 Device.line_difference(failed, expected: Device.read_expected_lines))
    assert_nil Device.unsynced_outcome(failed)
    lost = good_log(['blk: data synced 10000 bytes md5 00000000000000000000000000000000', 'blk: data unsynced absent', 'blk: done'])
    assert_match(/line 1: expected "blk: data synced 10000 bytes md5 bbf1/, Device.line_difference(lost, expected: Device.read_expected_lines))
    assert_match(/line 1: .*got "blk: data synced failed"/,
                 Device.line_difference(good_log(['blk: data synced failed', 'blk: data unsynced absent', 'blk: done']),
                                        expected: Device.read_expected_lines))
  end

  # A first boot's serial: the storage domain's log records of each step, then the
  # test module's lines.
  def first_boot_log(steps, size:)
    logged = steps.map { |step| record(step, seq: 5) }.join
    "#{logged}#{good_log(["blk: data size #{size} MiB", 'blk: data synced absent', *Device.write_expected_lines])}"
  end

  GROWN = 'erx_blk_service: data partition set to 64946 MiB, the medium\'s grown end'
  FORMATTED = 'notice: storage: data partition fresh; formatting f2fs, 64946 MiB'
  MOUNTED = 'notice: storage: data partition mounted, f2fs, 64946 MiB'

  # The larger disk's first boot logs the growth, the format and the mount, each at the
  # grown size, and statfs gives more than half of it; a boot that did not grow, logged
  # no format, or whose statfs gave the packed size, differs.
  def test_a_first_boot_on_the_larger_disk_logs_its_steps_at_the_grown_size
    mib = Device.grown_mib(Device::GROWN_BYTES)
    assert_equal 64_946, mib
    steps = %i[grown formatted mounted]
    log = first_boot_log([GROWN, FORMATTED, MOUNTED], size: 60_000)
    assert_nil Device.line_difference(log, expected: Device.fresh_expected_lines)
    assert_nil Device.fresh_difference(log, steps: steps, mib: mib)
    assert_match(/logged formatted 64946 MiB, mounted 64946 MiB, not grown/,
                 Device.fresh_difference(first_boot_log([FORMATTED, MOUNTED], size: 60_000), steps: steps, mib: mib))
    packed = first_boot_log([GROWN.sub('64946', '128'), FORMATTED.sub('64946', '128'), MOUNTED.sub('64946', '128')], size: 120)
    assert_match(/logged grown 128 MiB/, Device.fresh_difference(packed, steps: steps, mib: mib))
    assert_match(/statfs of \/data gave 120 MiB/,
                 Device.fresh_difference(first_boot_log([GROWN, FORMATTED, MOUNTED], size: 120), steps: steps, mib: mib))
    assert_equal({ mounted: [64_946] }, Device.logged_steps(record(MOUNTED)))
    twice = first_boot_log([GROWN, FORMATTED, MOUNTED, MOUNTED], size: 60_000)
    assert_match(/mounted 64946 MiB, mounted 64946 MiB, not/, Device.fresh_difference(twice, steps: steps, mib: mib))
  end

  # An earlier volume's file seen on a first boot is a difference of the module's lines.
  def test_an_earlier_file_on_a_first_boot_is_a_difference
    log = good_log(['blk: data size 100 MiB', 'blk: data synced present', *Device.write_expected_lines])
    assert_match(/line 2: expected "blk: data synced absent"/, Device.line_difference(log, expected: Device.fresh_expected_lines))
  end

  # The recovery boot logs the warning line and the mount; under its option the word
  # precedes the module's arguments.
  def test_the_recovery_boot_logs_the_warning_and_the_mount
    warning = 'warning: storage: data partition does not mount (eintegrity); erx.data=format: formatting it, 129 MiB, ' \
              'its files are lost'
    log = first_boot_log([warning, MOUNTED.sub('64946', '129')], size: 100)
    assert_nil Device.fresh_difference(log, steps: %i[recovered mounted], mib: 129)
    assert_match(/logged mounted 129 MiB, not recovered 129 MiB/,
                 Device.fresh_difference(first_boot_log([MOUNTED.sub('64946', '129')], size: 100), steps: %i[recovered mounted], mib: 129))
    assert_equal 'erx.data=format erx.arg=-pa erx.arg=/test/blk erx.arg=-run erx.arg=erx_blk_check erx.arg=data_fresh',
                 Device.command_line('hvf', arguments: Device::FRESH_ARGUMENTS, words: [Device::DATA_FORMAT_WORD])
  end

  # Writing the image again replaces the disk's start, holes included, and keeps every
  # byte past the image's end.
  def test_writing_the_image_again_keeps_the_bytes_past_it
    Dir.mktmpdir do |directory|
      image = File.join(directory, 'image')
      disk = File.join(directory, 'disk')
      File.binwrite(image, "new#{"\0" * ((3 << 20) - 3)}")
      File.binwrite(disk, 'o' * (4 << 20))
      Device.write_again(image: image, disk: disk)
      bytes = File.binread(disk)
      assert_equal 4 << 20, bytes.bytesize
      assert_equal File.binread(image), bytes.byteslice(0, 3 << 20)
      assert_equal 'o' * (1 << 20), bytes.byteslice(3 << 20, 1 << 20)
    end
  end

  def test_a_first_boot_that_did_not_sync_is_a_difference
    log = good_log(['blk: data unsynced written', 'blk: data synced failed', 'blk: done'])
    assert_match(/line 2: .*got "blk: data synced failed"/, Device.line_difference(log, expected: Device.write_expected_lines))
    assert_nil Device.line_difference(good_log(Device.write_expected_lines), expected: Device.write_expected_lines)
  end

  def test_a_missing_unsynced_line_is_a_difference
    log = good_log([Device.read_expected_lines.first, 'blk: done'])
    assert_match(/line 2: expected a line matching .*, got "blk: done"/, Device.line_difference(log, expected: Device.read_expected_lines))
  end

  def finished_image(directory, write: Device::WRITE_SECTORS)
    path = Image.create(directory: directory, name: 'disk.img', sectors: Device::SECTORS)
    File.open(path, 'r+b') { |file| write.each { |index| file.pwrite(Image.pattern(index, tag: Image::GUEST_TAG), index * 512) } }
    path
  end

  def test_an_image_with_exactly_the_guest_writes_is_as_expected
    Dir.mktmpdir('erx-block-device-') { |directory| assert_nil Device.image_difference(finished_image(directory)) }
  end

  def test_an_image_the_guest_did_not_write_or_wrote_too_much_is_reported
    Dir.mktmpdir('erx-block-device-') do |directory|
      assert_equal 'disk sectors not as expected: 7 differ', Device.image_difference(finished_image(directory, write: [3]))
    end
    Dir.mktmpdir('erx-block-device-') do |directory|
      assert_equal 'disk sectors not as expected: 5 differ', Device.image_difference(finished_image(directory, write: [3, 5, 7]))
    end
    Dir.mktmpdir('erx-block-device-') do |directory|
      path = finished_image(directory)
      File.truncate(path, 8 * 512)
      assert_equal 'disk sectors not as expected: 8 out_of_range, 9 out_of_range, 10 out_of_range, 11 out_of_range, ' \
                   '12 out_of_range, 13 out_of_range, 14 out_of_range, 15 out_of_range', Device.image_difference(path)
    end
  end
end
