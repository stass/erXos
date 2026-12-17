# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'abi'
require_relative 'block_image'
require_relative 'bounded_file'
require_relative 'erlang_apps'
require_relative 'error'
require_relative 'fiasco'
require_relative 'medium_image'
require_relative 'native_root'
require_relative 'oracle'
require_relative 'output_directory'
require_relative 'production_image'
require_relative 'qemu'
require_relative 'runner'
require_relative 'runtime'

module Erx
  # The virtio-mmio block driver end to end on QEMU virt: the harness attaches a raw
  # disk image whose sectors hold known patterns (block_image.rb), the system boots,
  # and a test module, erx_blk_check (GUEST_SOURCE), drives the block driver through
  # its public calls: it reads the sectors, is refused a read past the end, and
  # writes two sectors of its own; then, from the system domain, it restarts the
  # driver through the storage domain's driver-control facet. The driver runs in the storage domain, which the
  # development manifest gives the block unit, so the module, started in the system
  # domain, waits for storage@erxos to run erx_storage, loads its own object code
  # there and runs each step at that node over erpc; the system domain prints the
  # lines the step answers on its standard output, which reaches the serial line as
  # debug log records of its space (DRIVER_LINE), and the harness then reads the image
  # back.
  #
  # The module is test code, so it reaches the guest only in a test image: the
  # harness compiles it with the stock oracle's erlc, adds the beam to the system
  # release under GUEST_PATH through ProductionImage's test entry point, which marks
  # the archive so the kernel's banner says it is a test image, and starts it with
  # the kernel command line's erx.arg words `-pa GUEST_PATH -run erx_blk_check main`.
  # Checks::TEST_IMAGE_BUILDERS holds that this file and the oracle's QEMU run alone
  # build test images.
  #
  # The guest's lines, in this order and no others starting with "blk: ", each ended
  # by a newline (a carriage return before it is allowed) and each perhaps opened by
  # the command shell's PROMPT, which ends no line:
  #
  #   blk: transport version 2      the device's virtio-mmio transport is version
  #                                 TRANSPORT_VERSION, the one the driver runs
  #   blk: capacity 16 sectors      the device reports SECTORS sectors of 512 bytes
  #   blk: read sector I ok         for I in 0 ... SECTORS - 1, in order: the sector
  #                                 read back holds BlockImage.pattern(I, HOST_TAG)
  #   blk: read sector 16 refused   a read of sector SECTORS is refused, with the
  #                                 device untouched
  #   blk: wrote sector I           for I in WRITE_SECTORS, in order: the driver wrote
  #                                 BlockImage.pattern(I, GUEST_TAG) and the device
  #                                 completed the request with a good status
  #   blk: flushed                  the driver's flush, a virtio flush request,
  #                                 completed with a good status
  #   blk: control restart block ok the system domain restarted the driver through
  #                                 storage_ctl, the storage domain's driver-control
  #                                 facet, as the system shell does with
  #                                 erx_driver_ctl:restart(erx:cap(storage_ctl), block),
  #                                 and erx_blk names a new process at the storage node
  #   blk: control restart flux refused
  #                                 a unit the storage domain does not hold is refused
  #   blk: dev status ok            /dev holds one directory, the block device's, whose
  #                                 status names unit block, virtio,mmio and a holder
  #                                 domain
  #   blk: dev ctl reset ok         "reset" and a newline written to its ctl restarted
  #                                 the driver through the same facet: erx_blk names a
  #                                 new process
  #   blk: dev ctl bogus refused    any other word written to ctl fails with einval
  #   blk: read sector 0 again ok   the new driver reads sector 0's host pattern
  #   blk: done                     the last line; the harness ends the guest on it
  #
  # A step that fails is reported as "blk: read sector I failed", "blk: wrote
  # sector I failed" or a control line ending "failed" and what the step saw, and a guest whose driver did not start prints "blk: no driver"
  # and then "blk: done"; any line other than the above fails the suite. Other lines
  # the guest prints are not the test module's and are ignored.
  #
  # A second boot attaches a medium laid out by the ABI file's medium layout
  # (medium_image.rb) and starts the test module's `medium` entry, which drives the
  # block service's windows (erx_blk_service, erx_blk_window). For each window, in
  # MediumImage::ROLES order, the lines are
  #
  #   blk: window R sectors N       the window on role R's partition has N sectors
  #   blk: window R sector 0 holds host S
  #   blk: window R sector N-1 holds host E
  #                                 its first and last sectors hold the host's pattern
  #                                 of the medium's sectors S and E, so the window maps
  #                                 its sectors to the partition's, and only those; the
  #                                 vault's and the data window's have no "sector 0"
  #                                 line, since their first blocks hold the packer's
  #                                 partition stamp, which the first boot formats over
  #                                 on the data partition (fresh_medium)
  #   blk: window R sector N refused
  #                                 a read past its end is refused with erange
  #
  # then "blk: window data wrote sector N-1", the data window's last sector rewritten
  # with the guest's pattern of the medium sector it read there, "blk: window vault
  # write sector N refused", a write past the vault's end refused with erange, and
  # "blk: done". The harness then reads the medium back. medium_expected_lines holds
  # the sequence; a failed step prints "failed" in its line, a sector that holds
  # something else "holds other", and a guest without the service "blk: no windows".
  #
  # The power cut, M6's exit criterion (docs/plan.md): a fresh medium, two boots on it.
  # The first formats /data's F2FS volume, as a first boot does, and starts the module's
  # `data_write`, which reaches the volume through the file module, and prints
  #
  #   blk: data unsynced written    it opened /data/unsynced and wrote DATA_BYTES bytes,
  #                                 data_content(1), with neither sync nor close
  #   blk: data synced 10000 bytes  it opened /data/synced, wrote data_content(0) and
  #                                 file:sync returned ok
  #   blk: done
  #
  # and a process that never ends holds both files open, so nothing closes them. The
  # harness kills QEMU as soon as it reads "blk: done": that is the power cut. The second
  # boot, on the same medium, starts `data_read`, which prints
  #
  #   blk: data synced 10000 bytes md5 H
  #                                 /data/synced read back is DATA_BYTES bytes with the
  #                                 MD5 digest H of data_content(0), which the harness
  #                                 computes itself
  #   blk: data unsynced R          what is left of the unsynced file: "absent", or "N
  #                                 bytes prefix" when its N bytes begin data_content(1),
  #                                 or "N bytes other" when they do not; F2FS may have
  #                                 checkpointed part of an unsynced write or none, so "absent" and "N
  #                                 bytes prefix" pass and the run's notes say which it
  #                                 saw, and "other", bytes nobody wrote, fails
  #   blk: done
  #
  # A step that fails prints "failed" in its line. Killing QEMU loses what the guest has
  # not yet handed the device, not what the device completed into the host's page cache
  # (docs/track, the block service's flush).
  #
  # The first boot on a larger disk (docs/design-storage.md, "Verification and testing"):
  # the packed medium, its data partition the layout's minimum, at the start of a sparse
  # file of GROWN_BYTES. Its first boot starts the module's `data_fresh`, which prints
  #
  #   blk: data size N MiB          statfs of /data's grant gave N MiB, which must be
  #                                 more than half of the grown partition and no more
  #                                 than all of it
  #   blk: data synced absent       /data/synced is not there
  #
  # ("data size failed: R", "data synced present" and "data synced failed: R" are the
  # lines that fail), and then the first power-cut boot's lines. The serial line must show
  # each step a first boot logs exactly once, each naming the grown partition's size: the
  # block service's growth, the mount step's format and its mount (STEP_LINES); a second
  # line of a step is a storage domain that ended and started again. The harness then writes the packed
  # medium over the disk's start again, as writing the published image to a reused card
  # does, so the bytes past the image are the earlier installation's volume, with the file
  # it synced, and boots it again: the same lines and steps, /data/synced absent though
  # the earlier volume's blocks past the image may still hold its data. A third boot on that medium starts `data_read`, reads
  # the file the second wrote back, and logs the mount alone.
  #
  # The reboot (docs/design-system.md, "Shutting down", step 2): a fresh medium, two boots
  # on it. The first formats /data's volume and starts `data_reboot`, which writes and
  # closes /data/rebooted, data_content(2), without a sync, and at once asks the
  # coordinator for the machine's end, erx_machine:request(reset, <<"root">>), the one
  # entry root's `reboot` reaches through the `machine` tree, and prints
  #
  #   blk: data rebooted written    the file is written and closed
  #   blk: reboot ok                the coordinator accepted the end
  #   blk: done
  #
  # and the harness waits for the end's own line, REBOOT_END, which follows the freeze;
  # -no-reboot turns the reset into QEMU's exit. The volume's checkpoint period is 5 s,
  # so the write is in no periodic checkpoint unless the freeze writes it. The medium's
  # data volume must then end in an unmount checkpoint, which only a freeze or an unmount
  # writes (docs/design-f2fs.md, "Freezing"; unmount_difference). The second boot starts
  # `data_rebooted`, which prints
  #
  #   blk: data rebooted 10000 bytes md5 H
  #                                 /data/rebooted read back whole, H the MD5 digest of
  #                                 data_content(2)
  #   blk: done
  #
  # The recovery (driver_domains.rb's corrupt volume, which BlockDevice::Run#boot_corrupt_and_recover
  # runs): after the boot whose storage domain ends on the corrupt volume, the same medium
  # boots with DATA_FORMAT_WORD on the kernel command line and starts `data_fresh`; its
  # lines are as above, its serial line shows the recovery option's warning line and the
  # mount, each naming the data partition's size, and the vault's partition holds the same
  # bytes as before the medium's first boot.
  module BlockDevice
    SECTORS = 16
    TRANSPORT_VERSION = 2
    WRITE_SECTORS = [3, 7].freeze
    # The driver-control lines of the first boot (header), after its writes.
    CONTROL_LINES = ['blk: control restart block ok', 'blk: control restart flux refused',
                     'blk: dev status ok', 'blk: dev ctl reset ok', 'blk: dev ctl bogus refused',
                     'blk: read sector 0 again ok'].freeze
    DISK_NAME = 'disk.img'
    # The windows whose first sector the medium boot leaves to the packer's partition
    # stamp: the partitions the first boot formats.
    STAMPED = %i[vault data].freeze
    # Seconds the guest has, after its banner, to print the line "blk: done".
    GUEST_SECONDS = 120
    # The command shell's prompt (DEFAULT_PROMPT in erlang/apps/erx_shell/src/erx_shell.erl),
    # which ends no line and so may open the driver's next one; it is not part of the
    # driver's line.
    PROMPT = '% '
    # The test module prints through the system domain's standard output, which reaches the
    # console as debug log records of its space (NativeRoot::DOMAIN_RECORD), so a driver
    # line is the text of a record, perhaps opened by PROMPT; a bare line is someone else's.
    # DRIVER_HEAD is what comes before the text, for the reader and the checkpoint alike.
    DRIVER_HEAD = /(?:#{Regexp.escape(PROMPT)})?#{NativeRoot::DOMAIN_RECORD}/n
    DRIVER_LINE = /\A#{DRIVER_HEAD}(?<text>blk: .*)\z/n
    # The test module, the guest directory its beam is packed in, and the kernel command
    # line words that start it after the release.
    GUEST_SOURCE = 'test/guest/block_device/erx_blk_check.erl'
    GUEST_MODULE = 'erx_blk_check'
    GUEST_PATH = '/test/blk'
    GUEST_ARGUMENTS = ['-pa', GUEST_PATH, '-run', GUEST_MODULE, 'main'].freeze
    MEDIUM_ARGUMENTS = ['-pa', GUEST_PATH, '-run', GUEST_MODULE, 'medium'].freeze
    MEDIUM_NAME = 'medium.img'
    WRITE_ARGUMENTS = ['-pa', GUEST_PATH, '-run', GUEST_MODULE, 'data_write'].freeze
    READ_ARGUMENTS = ['-pa', GUEST_PATH, '-run', GUEST_MODULE, 'data_read'].freeze
    FRESH_ARGUMENTS = ['-pa', GUEST_PATH, '-run', GUEST_MODULE, 'data_fresh'].freeze
    REBOOT_ARGUMENTS = ['-pa', GUEST_PATH, '-run', GUEST_MODULE, 'data_reboot'].freeze
    REBOOTED_ARGUMENTS = ['-pa', GUEST_PATH, '-run', GUEST_MODULE, 'data_rebooted'].freeze
    # The line the end path writes as it resets the machine (erx_machine_end), after the
    # ordered end's freeze, and the seconds it has after "blk: done": the coordinator's
    # 4 s wait for the stop of the domains and its 5 s for the freeze, and room for init's
    # stop.
    REBOOT_END = { name: 'machine-end', pattern: /erx: end reset/n, seconds: 60 }.freeze
    # The larger disk's length, the largest medium /data supports: its data partition
    # medium_data_sectors_max sectors from data_start, a 64 GB card's (abi/medium.txt), so
    # its grown partition is the largest the format admits; and the seconds a boot on it
    # has, its first boot's format of the grown partition included.
    GROWN_BYTES = (MediumImage.constant('data_start') + MediumImage.constant('data_sectors_max')) *
                  MediumImage::SECTOR_BYTES
    GROWN_SECONDS = 300
    # The kernel command line word of the recovery option (docs/design-storage.md, "The
    # recovery option").
    DATA_FORMAT_WORD = 'erx.data=format'
    # The data_fresh line of /data's size.
    SIZE_LINE = /\Ablk: data size (?<mib>\d+) MiB\z/n
    # The lines the storage steps log, by step, each naming the data partition's size in
    # MiB (docs/design-storage.md, "The first boot" and "The recovery option").
    STEP_LINES = {
      grown: /erx_blk_service: data partition set to (?<mib>\d+) MiB, the medium's grown end/n,
      formatted: /storage: data partition fresh; formatting f2fs, (?<mib>\d+) MiB/n,
      recovered: /storage: data partition does not mount \(eintegrity\); erx\.data=format: formatting it, (?<mib>\d+) MiB, its files are lost/n,
      mounted: /storage: data partition mounted, f2fs, (?<mib>\d+) MiB/n
    }.freeze
    # The bytes write_again and partition_digest read at a time.
    CHUNK_BYTES = 1 << 20
    # The length of each power-cut file: more than two 4 KiB blocks, so the synced file's
    # data spans several blocks.
    DATA_BYTES = 10_000
    # The second boot's report on the unsynced file: any outcome but bytes nobody wrote
    # passes (header).
    UNSYNCED_LINE = /\Ablk: data unsynced (?:absent|\d+ bytes prefix)\z/n
    ERLC_DEADLINE = 120
    # The most serial text read back, and the most of a guest line quoted in a report.
    SERIAL_BYTES = 1 << 20
    QUOTE_BYTES = 120

    module_function

    # The driver's lines for a good run.
    def expected_lines
      ["blk: transport version #{TRANSPORT_VERSION}",
       "blk: capacity #{SECTORS} sectors",
       *(0...SECTORS).map { |index| "blk: read sector #{index} ok" },
       "blk: read sector #{SECTORS} refused",
       *WRITE_SECTORS.map { |index| "blk: wrote sector #{index}" },
       'blk: flushed',
       *CONTROL_LINES,
       'blk: done']
    end

    # The lines of a good run of the medium boot.
    def medium_expected_lines
      windows = MediumImage.windows
      ["blk: capacity #{MediumImage.sectors} sectors",
       *windows.flat_map do |window|
         ["blk: window #{window.role} sectors #{window.sectors}",
          *("blk: window #{window.role} sector 0 holds host #{window.start}" unless STAMPED.include?(window.role)),
          "blk: window #{window.role} sector #{window.sectors - 1} holds host #{window.last}",
          "blk: window #{window.role} sector #{window.sectors} refused"]
       end,
       "blk: window data wrote sector #{windows.find { |window| window.role == :data }.sectors - 1}",
       "blk: window vault write sector #{windows.find { |window| window.role == :vault }.sectors} refused",
       'blk: done']
    end

    # The power-cut files' content: bytes bytes, DATA_BYTES unless named, byte I holding
    # (I + seed) mod 251. The soak's files follow the same rule (SoakJudge.payload).
    def data_content(seed, bytes: DATA_BYTES)
      cycle = (0...251).map { |index| (index + seed) % 251 }.pack('C*')
      (cycle * ((bytes / 251) + 1)).byteslice(0, bytes)
    end

    # The lines of a good first power-cut boot, cut on its last.
    def write_expected_lines
      ['blk: data unsynced written', "blk: data synced #{DATA_BYTES} bytes", 'blk: done']
    end

    # The lines of a good second power-cut boot; one is a pattern every outcome that passes matches.
    def read_expected_lines
      ["blk: data synced #{DATA_BYTES} bytes md5 #{Digest::MD5.hexdigest(data_content(0))}", UNSYNCED_LINE, 'blk: done']
    end

    # The lines of a good first reboot boot, before the machine's end.
    def reboot_expected_lines = ['blk: data rebooted written', 'blk: reboot ok', 'blk: done']

    # The lines of a good boot after the reboot: the file the first wrote, whole.
    def rebooted_expected_lines
      ["blk: data rebooted #{DATA_BYTES} bytes md5 #{Digest::MD5.hexdigest(data_content(2))}", 'blk: done']
    end

    # What the second boot saw of the unsynced file, as its line says it, or nil.
    def unsynced_outcome(bytes)
      line = guest_lines(bytes).find { |guest| UNSYNCED_LINE.match?(guest) }
      line&.delete_prefix('blk: data unsynced ')
    end

    # What the medium must hold after a good run: the host's pattern in every window's
    # first and last sector but the data window's last, which the guest rewrote, and the
    # first of the vault's and the data window's, which hold the packer's partition stamp
    # (MediumImage.stamps) until a first boot formats their partitions.
    def medium_expected_tags
      windows = MediumImage.windows
      data = windows.find { |window| window.role == :data }
      windows.flat_map { |window| [*(window.start unless STAMPED.include?(window.role)), window.last] }
             .to_h { |index| [index, index == data.last ? BlockImage::GUEST_TAG : BlockImage::HOST_TAG] }
    end

    # The lines of a good boot of data_fresh: /data's size, any, and no earlier file, then
    # the first power-cut boot's.
    def fresh_expected_lines = [SIZE_LINE, 'blk: data synced absent', *write_expected_lines]

    # Whole MiB of sectors.
    def mib_of(sectors) = sectors * MediumImage::SECTOR_BYTES >> 20

    # The data partition's length in MiB once a first boot has grown it on a medium of bytes:
    # from its start to the grown end, the medium's end rounded down to the erase unit
    # (docs/design-storage.md, "The boot medium's table"; the cap at 2^32 sectors lies past
    # GROWN_BYTES).
    def grown_mib(bytes)
      erase = MediumImage.constant('erase_sectors')
      mib_of((bytes / MediumImage::SECTOR_BYTES / erase * erase) - MediumImage.constant('data_start'))
    end

    # The steps the serial bytes logged, by step, each with the sizes its lines named, in order.
    def logged_steps(bytes)
      STEP_LINES.to_h { |step, pattern| [step, bytes.b.scan(pattern).map { |(mib)| mib.to_i }] }
                .reject { |_step, sizes| sizes.empty? }
    end

    # How a data_fresh boot's serial bytes differ from a boot that logged each of steps
    # (STEP_LINES' names) once and no other, each naming a partition of mib MiB, and whose
    # statfs of /data gave more than half of it and no more, or nil. A step logged twice is a
    # storage domain that ended and started again.
    def steps_difference(bytes, steps:, mib:)
      logged = logged_steps(bytes)
      return if logged == steps.to_h { |step| [step, [mib]] }

      "the storage steps logged #{steps_text(logged)}, not #{steps.map { |step| "#{step} #{mib} MiB" }.join(', ')}"
    end

    def fresh_difference(bytes, steps:, mib:)
      size = guest_lines(bytes).filter_map { |line| line[SIZE_LINE, :mib]&.to_i }.first
      steps_difference(bytes, steps: steps, mib: mib) ||
        ("statfs of /data gave #{size || 'no'} MiB, not more than half of its #{mib} MiB partition" unless size && size > mib / 2 && size <= mib)
    end

    def steps_text(logged)
      return 'none' if logged.empty?

      logged.flat_map { |step, sizes| sizes.map { |size| "#{step} #{size} MiB" } }.join(', ')
    end

    # Writes the medium at image over the start of disk, as writing a published image to a
    # reused card does: disk's first bytes become image's, its holes zeros, and every byte
    # past image's end stays as it was. A chunk that already matches is not written, so a
    # sparse disk stays sparse.
    def write_again(image:, disk:)
      raise Error, 'the disk is shorter than the image' if File.size(disk) < File.size(image)

      File.open(image, File::RDONLY | File::NOFOLLOW) do |input|
        File.open(disk, File::RDWR | File::NOFOLLOW) do |output|
          input.binmode
          output.binmode
          (0...input.size).step(CHUNK_BYTES) do |at|
            bytes = input.pread(CHUNK_BYTES, at)
            output.pwrite(bytes, at) unless output.pread(bytes.bytesize, at) == bytes
          end
        end
      end
    rescue SystemCallError, IOError => error
      raise Error, "cannot write the image again: #{error.message}"
    end

    # The bytes of the data volume's two superblock copies, its first two 4096-byte blocks
    # (abi/formats/f2fs.txt).
    VOLUME_PAIR_BYTES = 2 * 4096

    # Inverts every byte of the medium's data volume's superblock pair, so the volume's
    # files remain but its metadata no longer checks.
    def corrupt_volume(path)
      offset = MediumImage.constant('data_start') * MediumImage::SECTOR_BYTES
      File.open(path, File::RDWR | File::NOFOLLOW) do |medium|
        medium.binmode
        bytes = medium.pread(VOLUME_PAIR_BYTES, offset)
        medium.pwrite(bytes.bytes.map { |byte| byte ^ 0xff }.pack('C*'), offset)
      end
    end

    # Why the medium's data volume does not end in an unmount checkpoint, or nil when it
    # does: the newer by version of the two checkpoint packs' headers, at the superblock's
    # cp_blkaddr and one segment on (abi/formats/f2fs.txt), has f2fs_cp_umount set. A
    # periodic checkpoint never sets it; a freeze's and an unmount's always do.
    def unmount_difference(path)
      codec = MediumImage::CODEC
      block = 1 << codec.constant('f2fs_log_block_size')
      start = MediumImage.constant('data_start') * MediumImage::SECTOR_BYTES
      File.open(path, File::RDONLY | File::NOFOLLOW) do |medium|
        medium.binmode
        super_at = start + codec.constant('f2fs_super_offset')
        segment = 1 << f2fs_field(medium, super_at, 'erx_f2fs_super_block', 'log_blocks_per_seg')
        packs = [0, segment].map { |blocks| start + ((f2fs_field(medium, super_at, 'erx_f2fs_super_block', 'cp_blkaddr') + blocks) * block) }
        newest = packs.max_by { |at| f2fs_field(medium, at, 'erx_f2fs_checkpoint', 'checkpoint_ver') }
        return if f2fs_field(medium, newest, 'erx_f2fs_checkpoint', 'ckpt_flags').anybits?(codec.constant('f2fs_cp_umount'))

        "the data volume's last checkpoint, version #{f2fs_field(medium, newest, 'erx_f2fs_checkpoint', 'checkpoint_ver')}, " \
          'is no unmount checkpoint'
      end
    end

    # The unsigned little-endian field name of the F2FS layout (abi/formats/f2fs.txt) that
    # starts at byte at of medium, read where the layout places it.
    def f2fs_field(medium, at, layout, name)
      field = ABI::Generated::SCHEMA.types.fetch(layout).fields.find { |candidate| candidate.name == name }
      bytes = medium.pread(field.type.size, at + field.offset)
      raise Error, "the medium ends inside #{layout}.#{name}" unless bytes&.bytesize == field.type.size

      bytes.unpack1({ 4 => 'V', 8 => 'Q<' }.fetch(field.type.size))
    end

    # The SHA-256 digest of the suite medium's partition of role (MediumImage.windows).
    def partition_digest(path, role)
      window = MediumImage.windows.find { |candidate| candidate.role == role }
      File.open(path, File::RDONLY | File::NOFOLLOW) do |medium|
        medium.binmode
        digest = Digest::SHA256.new
        (0...(window.sectors * MediumImage::SECTOR_BYTES)).step(CHUNK_BYTES) do |at|
          digest << medium.pread(CHUNK_BYTES, (window.start * MediumImage::SECTOR_BYTES) + at)
        end
        digest.hexdigest
      end
    end

    # The sectors of the medium that are not as expected, or nil when all are.
    def medium_image_difference(path)
      results = BlockImage.check(path: path, sectors: MediumImage.sectors, expected: medium_expected_tags,
                                 max_sectors: MediumImage::MAX_SECTORS)
      wrong = results.reject { |result| result.status == :match }.map { |result| "#{result.index} #{result.status}" }
      # The table's records too, byte for byte: the vault's refused write named the data
      # record's sector. check has already found path a bounded regular file.
      changed = File.open(path, File::RDONLY | File::NOFOLLOW) do |input|
        input.binmode
        MediumImage.records.reject { |sector, bytes| input.pread(bytes.bytesize, sector * BlockImage::SECTOR_BYTES) == bytes }
      end
      wrong += changed.keys.map { |sector| "#{sector} record" }
      return if wrong.empty?

      "medium sectors not as expected: #{wrong.join(', ')}"
    end

    # The driver's lines in the serial bytes, in order, each the text of its DRIVER_LINE
    # without the line ending, up to and including the first "blk: done"; whatever
    # follows it is not judged. Serial bytes come from the guest and are only compared
    # here; a report quotes them only through quote.
    def guest_lines(bytes)
      lines = bytes.b.split("\n").filter_map { |line| line.chomp("\r")[DRIVER_LINE, :text] }
      done = lines.index('blk: done')
      done ? lines.first(done + 1) : lines
    end

    # What the image must hold after a good run: the host's pattern everywhere
    # except the sectors the guest wrote.
    def expected_tags
      (0...SECTORS).to_h { |index| [index, WRITE_SECTORS.include?(index) ? BlockImage::GUEST_TAG : BlockImage::HOST_TAG] }
    end

    # The first way the guest's lines differ from expected, or nil. An expected line
    # is a string the guest's must equal or a pattern it must match. The guest's text
    # is quoted escaped and cut short.
    def line_difference(bytes, expected: expected_lines)
      actual = guest_lines(bytes)
      index = (0...[actual.size, expected.size].max).find { |at| !line_matches?(expected[at], actual[at]) }
      return if index.nil?

      "driver line #{index + 1}: expected #{quote(expected[index])}, got #{quote(actual[index])}"
    end

    def line_matches?(expected, actual)
      expected.is_a?(Regexp) ? !actual.nil? && expected.match?(actual) : expected == actual
    end

    # The sectors of the image that are not as expected, or nil when all are.
    def image_difference(path)
      results = BlockImage.check(path: path, sectors: SECTORS, expected: expected_tags)
      wrong = results.reject { |result| result.status == :match }
      return if wrong.empty?

      "disk sectors not as expected: #{wrong.map { |result| "#{result.index} #{result.status}" }.join(', ')}"
    end

    def quote(line)
      return 'no line' if line.nil?
      return "a line matching #{line.source}" if line.is_a?(Regexp)

      %("#{Terminal.escape(line.byteslice(0, QUOTE_BYTES))}")
    end

    # The checkpoints of one boot: the usual banner with its test-image line, then the
    # test module's last line, within seconds of the banner, on a machine of memory_mib.
    # A boot that ends the machine itself adds the end's line, ending.
    def checkpoints(memory_mib:, seconds: GUEST_SECONDS, ending: nil)
      [*Qemu.boot_transcript(memory_mib: memory_mib, test_image: true),
       { name: 'block-done', pattern: /^#{DRIVER_HEAD}blk: done\r?\n/n,
         seconds: seconds }.freeze, *[ending].compact].freeze
    end

    # The kernel command line of a boot under accel: the harness's words for it, words,
    # then one erx.arg word for each argument that starts the test module.
    def command_line(accel, arguments: GUEST_ARGUMENTS, words: [])
      [ProductionImage::Run::COMMAND_LINES[accel], *words, *arguments.map { |argument| "erx.arg=#{argument}" }].compact.join(' ')
    end

    class Run
      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @machine = ProductionImage::Machine.development(platform)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @notes = []
      end

      # Boots the development image under each accelerator with one disk, then judges
      # the guest's lines and the image. Returns { "<accelerator>-1cpu" => 'passed' }
      # (the driver test runs one CPU); any disagreement raises.
      def call(accels:, jobs: 4, build: true)
        image = test_image_for(accels: accels, jobs: jobs, build: build)
        accels.to_h { |accel| ["#{accel}-1cpu", run_one(accel, image) && run_medium(accel, image) && run_power_cut(accel, image) && run_reboot(accel, image) &&
                                              run_grown(accel, image)] }
      end

      # What the runs saw that passes either way: the unsynced file's outcome.
      def notes = @notes.dup.freeze

      # The test image with the test module, which the driver domains suite boots too
      # (driver_domains.rb); build builds the kernel first.
      def test_image_for(accels:, jobs:, build:)
        unless accels.all? { |accel| %w[tcg hvf].include?(accel) }
          raise Error, 'the block device test image boots under tcg or hvf'
        end
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        test_image(fiasco)
      end

      # One boot of image on a fresh medium laid out by the ABI file, the test module
      # started with arguments, judged by its lines, of which the last is due within
      # seconds of the banner. Returns 'passed'; any disagreement raises.
      def boot_fresh_medium(accel, image, arguments:, expected:, seconds: GUEST_SECONDS)
        directory = run_directory(accel)
        disk = fresh_medium(directory)
        boot(accel, image, directory: directory, disk: disk, arguments: arguments, expected: expected, seconds: seconds) { nil }
      end

      # The corrupt volume (driver_domains.rb) and its recovery: a fresh medium whose /data a
      # first boot fills (data_write), whose volume's metadata the host then corrupts
      # (BlockDevice.corrupt_volume), a boot on it that runs arguments, and a boot under the
      # recovery option (header). The data partition must hold the same bytes after the
      # corrupt boot as before it: a mount never writes to a volume it could not mount. The
      # recovery boot formats it and mounts /data, and the vault's partition is as the medium
      # was written. Each boot keeps its serial log in a directory of its own beside the medium.
      def boot_corrupt_and_recover(accel, image, arguments:, expected:, seconds:)
        directory = run_directory(accel)
        disk = fresh_medium(directory)
        vault = BlockDevice.partition_digest(disk, :vault)
        boot(accel, image, directory: File.join(directory, 'fill'), disk: disk, arguments: WRITE_ARGUMENTS,
                           expected: BlockDevice.write_expected_lines) { nil }
        BlockDevice.corrupt_volume(disk)
        before = BlockDevice.partition_digest(disk, :data)
        boot(accel, image, directory: File.join(directory, 'corrupt'), disk: disk, arguments: arguments, expected: expected,
                           seconds: seconds) { BlockDevice.partition_digest(disk, :data) == before ? nil : 'the corrupt volume changed' }
        boot(accel, image, directory: File.join(directory, 'recover'), disk: disk, arguments: FRESH_ARGUMENTS,
                           expected: BlockDevice.fresh_expected_lines, words: [DATA_FORMAT_WORD]) do |serial|
          BlockDevice.fresh_difference(serial, steps: %i[recovered mounted], mib: BlockDevice.mib_of(MediumImage::SUITE_DATA_SECTORS)) ||
            (BlockDevice.partition_digest(disk, :vault) == vault ? nil : 'the recovery changed the vault partition')
        end
      end

      private

      # The raw disk, driven through erx_blk itself.
      def run_one(accel, image)
        directory = run_directory(accel)
        disk = BlockImage.create(directory: directory, name: DISK_NAME, sectors: SECTORS)
        boot(accel, image, directory: directory, disk: disk, arguments: GUEST_ARGUMENTS,
                           expected: BlockDevice.expected_lines) { BlockDevice.image_difference(disk) }
      end

      # The medium laid out by the ABI file, driven through the block service's windows.
      def run_medium(accel, image)
        directory = run_directory(accel)
        disk = fresh_medium(directory)
        boot(accel, image, directory: directory, disk: disk, arguments: MEDIUM_ARGUMENTS,
                           expected: BlockDevice.medium_expected_lines) { BlockDevice.medium_image_difference(disk) }
      end

      # The power cut: a fresh medium, a boot that writes and syncs a file under /data and
      # is killed on its last line, and a boot on the same medium that reads it back. Each
      # boot keeps its serial log in a directory of its own beside the medium.
      def run_power_cut(accel, image)
        directory = run_directory(accel)
        disk = fresh_medium(directory)
        boot(accel, image, directory: File.join(directory, 'write'), disk: disk, arguments: WRITE_ARGUMENTS,
                           expected: BlockDevice.write_expected_lines) { nil }
        boot(accel, image, directory: File.join(directory, 'read'), disk: disk, arguments: READ_ARGUMENTS,
                           expected: BlockDevice.read_expected_lines) { nil }
        outcome = BlockDevice.unsynced_outcome(read_serial(File.join(directory, 'read', 'serial.log')))
        @notes << "#{accel}: the unsynced file after the power cut: #{outcome}"
        'passed'
      end

      # The reboot (header): a fresh medium, a boot that writes a file under /data and asks
      # for the machine's end at once, whose medium must then end in an unmount checkpoint,
      # and a boot on the same medium that reads the file back. Each boot keeps its serial
      # log in a directory of its own beside the medium.
      def run_reboot(accel, image)
        directory = run_directory(accel)
        disk = fresh_medium(directory)
        boot(accel, image, directory: File.join(directory, 'reboot'), disk: disk, arguments: REBOOT_ARGUMENTS,
                           expected: BlockDevice.reboot_expected_lines, ending: REBOOT_END) { BlockDevice.unmount_difference(disk) }
        boot(accel, image, directory: File.join(directory, 'rebooted'), disk: disk, arguments: REBOOTED_ARGUMENTS,
                           expected: BlockDevice.rebooted_expected_lines) { nil }
      end

      # The first boot on a larger disk (header): an installation on the packed medium at the
      # start of GROWN_BYTES, the packed medium written over it again, a reinstallation on the
      # earlier one's bytes and a later boot that reads its file back. Each boot keeps its
      # serial log in a directory of its own beside the medium; a run that passes deletes the
      # two media, whose apparent size is the disk's.
      def run_grown(accel, image)
        directory = run_directory(accel)
        disk = packed_medium(directory)
        File.truncate(disk, GROWN_BYTES)
        mib = BlockDevice.grown_mib(GROWN_BYTES)
        first_boot = ->(serial) { BlockDevice.fresh_difference(serial, steps: %i[grown formatted mounted], mib: mib) }
        boot(accel, image, directory: File.join(directory, 'install'), disk: disk, arguments: FRESH_ARGUMENTS,
                           expected: BlockDevice.fresh_expected_lines, seconds: GROWN_SECONDS, &first_boot)
        again = packed_medium(OutputDirectory.prepare(root: @root, path: File.join(directory, 'image')))
        BlockDevice.write_again(image: again, disk: disk)
        boot(accel, image, directory: File.join(directory, 'reinstall'), disk: disk, arguments: FRESH_ARGUMENTS,
                           expected: BlockDevice.fresh_expected_lines, seconds: GROWN_SECONDS, &first_boot)
        boot(accel, image, directory: File.join(directory, 'later'), disk: disk, arguments: READ_ARGUMENTS,
                           expected: BlockDevice.read_expected_lines, seconds: GROWN_SECONDS) do |serial|
          BlockDevice.steps_difference(serial, steps: %i[mounted], mib: mib)
        end
        File.delete(disk, again)
        'passed'
      end

      # The packed medium, as the published image holds it, in directory: the table with the
      # layout's minimum data partition, the fresh sector and the stamps, and nothing else.
      def packed_medium(directory)
        MediumImage.create(directory: directory, name: MEDIUM_NAME, pieces: {}, data_sectors: MediumImage::PACKED_DATA_SECTORS)
      end

      # A medium laid out by the ABI file, as the packer leaves it, in directory: the
      # host's pattern in each window's first and last sector but the first of the vault's
      # and the data window's, which keep the partition stamp, so the first boot formats
      # the data partition (docs/design-storage.md, "The first boot").
      def fresh_medium(directory)
        stamped = MediumImage.windows.select { |window| STAMPED.include?(window.role) }.map(&:start)
        pieces = MediumImage.probes(MediumImage::SUITE_DATA_SECTORS).except(*stamped)
        MediumImage.create(directory: directory, name: MEDIUM_NAME, pieces: pieces)
      end

      def run_directory(accel)
        OutputDirectory.prepare(root: @root, path: File.join(@root, 'build/block-device',
                                                             "#{accel}-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}"),
                                mode: 0o700)
      end

      # One boot with disk attached and words on its kernel command line, judged by its lines
      # and then by the block, which is handed the serial bytes and may read the disk back.
      def boot(accel, image, directory:, disk:, arguments:, expected:, seconds: GUEST_SECONDS, words: [], ending: nil)
        serial = File.join(directory, 'serial.log')
        begin
          Qemu.new(root: @root, runner: @runner).run(platform: @machine.platform, accel: accel, image: image, memory_mib: @machine.memory_mib, directory: directory,
                                                     checkpoints: BlockDevice.checkpoints(memory_mib: @machine.memory_mib, seconds: seconds, ending: ending), disks: [QemuPlan::Disk.new(path: disk)],
                                                     command_line: BlockDevice.command_line(accel, arguments: arguments, words: words))
        rescue TranscriptTimeout => error
          # A driver that fails stops printing before "blk: done": say which step.
          raise Error, "block device on #{accel}: #{error.message}; " \
                       "#{BlockDevice.line_difference(read_serial(serial), expected: expected)}"
        end
        bytes = read_serial(serial)
        problem = BlockDevice.line_difference(bytes, expected: expected) || yield(bytes)
        raise Error, "block device on #{accel}: #{problem}" if problem

        'passed'
      end

      def read_serial(path) = BoundedFile.read(path, maximum: SERIAL_BYTES)

      # The production image with the test module added to its system release, as a
      # system file with a compiled receipt naming its source.
      def test_image(fiasco)
        directory = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/block-device/image'))
        cleared = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/block-device/guest-code'))
        code = OutputDirectory.prepare(root: @root, path: cleared)
        beam = compile(code)
        receipt = File.join(code, 'receipt.json')
        File.write(receipt, JSON.pretty_generate('version' => 1, 'kind' => 'compiled', 'artifact' => reference(beam),
                                                 'sources' => [reference(source)]))
        codec = ABI::Codec.new(ABI::Generator.plan(root: @root).schema)
        entry = { 'path' => "system#{GUEST_PATH}/#{GUEST_MODULE}.beam", 'kind' => codec.member('entry_kind', 'file'),
                  'flags' => codec.member('entry_flags', 'system'), 'id' => 'block-device-check', 'artifact' => beam,
                  'receipt' => receipt }
        added = ProductionImage::Added.new(entries: [entry], inputs: [beam, source, receipt], imports: {})
        ProductionImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker,
                            machine: @machine, fiasco: fiasco)
                       .build_test_image(directory: directory, added: added).single
      end

      # The test module's beam, compiled into directory by the stock oracle's erlc with
      # the flags of erXos's own applications.
      def compile(directory)
        erlc = File.join(File.dirname(Oracle.new(root: @root, runner: @runner).erl_path(Runtime::HOST_OTP_FLAVOUR)), 'erlc')
        @runner.run([erlc, *ErlangApps::FLAGS, '-o', directory, source], name: 'erlc-block-device-check',
                                                                          deadline: ERLC_DEADLINE, chdir: @root,
                                                                          env: Oracle::CLEAN_ERLANG_ENV)
        File.join(directory, "#{GUEST_MODULE}.beam")
      end

      def source = File.join(@root, GUEST_SOURCE)

      def reference(path) = { 'path' => path.delete_prefix("#{@root}/"), 'sha256' => Digest::SHA256.file(path).hexdigest }
    end
  end
end
