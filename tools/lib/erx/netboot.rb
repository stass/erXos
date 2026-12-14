# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'securerandom'
require 'shellwords'
require_relative 'error'
require_relative 'boot_partition'
require_relative 'bounded_file'
require_relative 'json_input'
require_relative 'line_escape'
require_relative 'netboot_entry'
require_relative 'no_follow'

module Erx
  # Puts a board's boot files where a TFTP server serves them, so the board's firmware
  # boots the build over the network instead of from a card (docs/design-platforms.md,
  # "Netbooting from a Mac"). The files are the boot partition's, boot/ beside the card
  # that `tools/erx pack --medium` wrote, the firmware's network boot root
  # (BootPartition); which files make the set is the card's build record's list
  # (BootPartition.listed_files), written from the same plan as the files.
  #
  # The TFTP root is a symbolic link this module owns, to a sibling directory that holds
  # one build. stage copies the set into a fresh sibling, checks every copy against the
  # record's SHA-256, and only then renames a new link over the old one, which rename(2)
  # does in one step: each file the server opens comes from one complete, checked set,
  # never from a copy in progress. The server resolves the link at each request (dnsmasq
  # 2.93's check_tftp_fileperm opens the root and the file's name afresh), so a boot that
  # runs across the moment of a swap can still read its first files from one build and
  # its later ones from the next; staging while the board is not booting avoids that.
  #
  # One stage runs at a time, under a lock file beside the link, so once the link names
  # the new sibling every other sibling of netboot's naming is stale, the previous build
  # or what an interrupted stage left, and is removed; a transfer the server has open
  # keeps reading the file it opened. Nothing at the root that netboot did not make is
  # replaced or removed, except a link, which it moves.
  #
  # The HTTP form (docs/design-platforms.md, "The HTTP form") serves the board whose
  # bootloader fetches boot.sig and boot.img over HTTP. Its link names a queue, a sibling
  # holding each distinct boot set's files once under sets/ and its entries numbered from
  # 1, each a signed image of one set (NetbootEntry); the boot server (NetbootServer) hands
  # the n-th download entry n. prepare writes a queue without touching the link, point
  # renames the link to a queue or the found target, withdrawing removes a queue and the
  # link while it names the queue, and stage_http is prepare of a one-entry queue, point
  # and the removal of stale siblings, under the same lock. A board run
  # (docs/design-bench.md, "The walk") calls prepare, point and withdrawing under the
  # lock it holds (locked).
  module Netboot
    # The board netboot stages for when no --platform names another.
    PLATFORM = 'raspi4b'
    # Where the TFTP root lies when no --tftp names another.
    DEFAULT_ROOT = '~/erxos-tftp'
    # Where the HTTP form's link lies when no --http names another.
    DEFAULT_HTTP_ROOT = '~/erxos-http'
    # A queue's directory of its distinct sets.
    SETS = 'sets'
    # A staged sibling's name is the link's, a dot and STAGED_HEX random hexadecimal
    # digits (staged_path).
    STAGED_HEX = 16
    # A word the shell takes as it is, which shell_line prints unquoted.
    PLAIN_WORD = %r{\A[\w./=:@+,-]+\z}

    # What stage put in place: root, the link the server serves; directory, the sibling it
    # names; commit and dirty, the record's source (nil when the build tree was no git
    # checkout); kernel, the SHA-256 of the bootable file the firmware loads.
    Staged = Data.define(:root, :directory, :commit, :dirty, :kernel)
    # A boot set: directory, holding its files; digests, each listed name to its SHA-256
    # (BootPartition.listed_files); and source, the card's build record's source.
    BootSet = Data.define(:directory, :digests, :source)
    # The found target of a board run (docs/design-bench.md, "The walk"): the directory the
    # link named when the run began, or nil when it named none.
    Found = Data.define(:target)
    # A queue, or the link naming it, that withdrawing could not remove; its message says
    # the commands that finish the removal.
    Withdrawal = Class.new(Error)
    # What withdrawing answers: the block's value, whether the link was removed, and the
    # Withdrawal of a removal that failed, or nil.
    Withdrawn = Data.define(:value, :link_removed, :failure) do
      # The value, once a failed removal, if there was one, is raised.
      def check! = failure ? raise(failure) : value
    end

    module_function

    # Stages medium's boot files (medium is the production image's directory, which holds
    # BootPartition::ENTRIES) into the TFTP root root, a link this module made or a path
    # that does not exist yet; anything else at root is refused and left alone.
    def stage(medium:, root:)
      set = boot_set(medium)
      link = File.expand_path(root)
      directory = locked(link) do
        check_link(link)
        staged = staged_path(link)
        Dir.mkdir(staged, 0o755)
        swapped = false
        begin
          copy(set.digests, from: set.directory, to: staged)
          swap(link, staged)
          swapped = true
        ensure
          FileUtils.rm_rf(staged) unless swapped
        end
        stale_siblings(link, keep: staged).each { |path| FileUtils.rm_rf(path) }
        staged
      end
      staged(link, directory, set)
    end

    # Stages medium's boot set for the HTTP form at root, a link this module made or a path
    # that does not exist yet: a queue of one entry signed with the key at key, the link
    # pointed at it, and every stale sibling removed. record names medium's build record,
    # as boot_set takes it. runner runs fsimg (Runner).
    def stage_http(medium:, root:, key:, runner:, fsimg:, record: BootPartition::RECORD)
      set = boot_set(medium, record: record)
      link = File.expand_path(root)
      queue = locked(link) do
        made = prepare(root: link, sets: [set], names: [SecureRandom.hex(16)], key: key, runner: runner, fsimg: fsimg)
        pointed = false
        begin
          point(root: link, target: made)
          pointed = true
        ensure
          FileUtils.rm_rf(made) unless pointed
        end
        stale_siblings(link, keep: made).each { |path| FileUtils.rm_rf(path) }
        made
      end
      staged(link, queue, set)
    end

    # The boot set of medium, the production image's directory or a set's that
    # BootPartition.write_set laid out: its boot/ and the files its build record, named
    # record, lists, which must include kernel8.img. The record's source is an object or
    # null, null for a set built from no erXos tree.
    def boot_set(medium, record: BootPartition::RECORD)
      record = read_record(File.join(medium, record))
      digests = BootPartition.listed_files(record)
      raise Error, "netboot: the build record lists no #{BootPartition::KERNEL}" unless digests.key?(BootPartition::KERNEL)
      raise Error, "netboot: the build record's source is neither an object nor null" unless
        record['source'].nil? || record['source'].is_a?(Hash)

      directory = File.join(medium, BootPartition::PARTITION)
      check_directories(directory, digests)
      BootSet.new(directory: directory, digests: digests, source: record['source'] || {})
    end

    # The found target of the link at root (Found).
    def found(root)
      link = File.expand_path(root)
      Found.new(target: File.symlink?(link) ? File.realpath(link) : nil)
    rescue Errno::ENOENT
      Found.new(target: nil)
    end

    # Writes a queue as a fresh sibling of the link at root and returns its path; the link
    # is not touched. Each distinct set of sets (by its digests) is copied once under
    # sets/ and checked; entry n, from 1, is a signed image of sets[n - 1] whose boot name
    # is names[n - 1], signed with the key at key (NetbootEntry.signing_key), opened once
    # here. With way_back, a walk's, one entry more is the way back: an empty entry, which
    # the boot server answers 404 so the bootloader falls back to the card. It is never the
    # found target's pair, since the link names whatever was staged last, not what the board
    # runs. A queue left half made is removed.
    def prepare(root:, sets:, names:, key:, runner:, fsimg:, way_back: false)
      raise Error, 'netboot: a queue takes one boot name for each of its sets' unless
        !sets.empty? && sets.size == names.size
      raise Error, 'netboot: a boot name repeats in the queue' unless names.uniq.size == names.size

      signing = NetbootEntry.signing_key(key)
      link = File.expand_path(root)
      check_link(link)
      queue = staged_path(link)
      Dir.mkdir(queue, 0o755)
      made = false
      begin
        copies = copy_sets(sets.uniq(&:digests), queue)
        sets.zip(names).each.with_index(1) do |(set, name), number|
          NetbootEntry.write(directory: File.join(queue, number.to_s), files: copies.fetch(set.digests),
                             names: set.digests.keys, name: name, key: signing, runner: runner, fsimg: fsimg)
        end
        Dir.mkdir(File.join(queue, (sets.size + 1).to_s), 0o755) if way_back
        made = true
      ensure
        FileUtils.rm_rf(queue) unless made
      end
      queue
    end

    # Renames the link at root to target, a directory beside it. Nothing but a link or
    # nothing at root is replaced.
    def point(root:, target:)
      link = File.expand_path(root)
      check_link(link)
      unless File.directory?(target) && !File.symlink?(target) &&
             File.realpath(File.dirname(target)) == File.realpath(File.dirname(link))
        raise Error, "netboot: #{target} is not a directory beside #{link}"
      end

      swap(link, target)
    end

    # Runs the block over queue, a queue prepare made beside the link at root, and then
    # withdraws the queue however the block ends: the link first, only while it names
    # queue, so an interruption anywhere, even between point and the block's next line,
    # leaves no link to a removed queue, and a link naming another queue is left alone.
    # Answers Withdrawn: the block's value, whether the link was removed and the
    # Withdrawal of a removal that failed, which leaves the queue in place while the link
    # names it and which the caller raises (Withdrawn#check!) once it has kept what it must.
    # When the block raised, its exception is what goes on, and a failed removal's message
    # is handed to out instead.
    def withdrawing(root:, queue:, out:)
      link = File.expand_path(root)
      value = yield
      removed, failure = withdraw(link, queue)
      withdrawn = Withdrawn.new(value: value, link_removed: removed, failure: failure)
    ensure
      # Only an exception, from the block or before withdrawn is made, reaches here
      # without it; withdrawing again is harmless where the first had begun.
      if withdrawn.nil? && link
        failure = withdraw(link, queue).last
        out.call(failure.message) if failure
      end
    end

    # Runs the block holding the lock file beside link, so stages and board runs never
    # overlap.
    def locked(link)
      lock = begin
        File.open("#{link}.lock", File::WRONLY | File::CREAT, 0o644)
      rescue Errno::ENOENT
        raise Error, "netboot: #{File.dirname(link)}, where the served link goes, does not exist"
      end
      lock.flock(File::LOCK_EX)
      yield
    ensure
      lock&.close
    end

    # The command line that serves root over TFTP and nothing else, for the Mac's adapter
    # interface and the user and group the server drops root to after binding port 69:
    # Homebrew's dnsmasq with DNS off (port 0) and no DHCP range, so it leaves addresses
    # to Internet Sharing; --tftp-secure serves only files the user owns.
    def server_command(root:, interface:, user:, group:)
      ['sudo', '/opt/homebrew/sbin/dnsmasq', '--keep-in-foreground', '--conf-file=/dev/null', '--port=0',
       '--enable-tftp', "--tftp-root=#{root}", '--tftp-secure', "--interface=#{interface}",
       "--user=#{user}", "--group=#{group}", '--log-facility=-']
    end

    # words as one line to paste into a shell, each quoted only when the shell would not
    # take it as it is (PLAIN_WORD).
    def shell_line(words) = words.map { |word| PLAIN_WORD.match?(word) ? word : Shellwords.escape(word) }.join(' ')

    def read_record(path)
      raise Error, "netboot: no build record #{path}; pack the board's card first (tools/erx pack --medium --platform NAME) " \
                   'or lay out the set again' unless File.file?(path)

      JsonInput.parse(BoundedFile.read(path, maximum: BootPartition::RECORD_BYTES),
                      max_bytes: BootPartition::RECORD_BYTES, label: path)
    end

    # Refuses a set whose boot/, or its overlays/ when the record lists a file there, is a
    # symbolic link or no directory: the copy opens each file without following a link only
    # at its last name, so a linked directory would read files from outside the set.
    def check_directories(directory, digests)
      overlays = digests.keys.any? { |name| name.start_with?('overlays/') }
      [directory, *(overlays ? [File.join(directory, 'overlays')] : [])].each do |path|
        raise Error, "netboot: #{path} is not a directory of the set; build it again" unless
          File.lstat(path).directory?
      rescue Errno::ENOENT
        raise Error, "netboot: #{path}, which the build record lists files in, is missing; build it again"
      end
    end

    # Refuses a link that is something other than a symbolic link; a link or nothing at all
    # is what stage replaces.
    def check_link(link)
      return unless File.exist?(link) && !File.symlink?(link)

      raise Error, "netboot: #{link} is not a symbolic link; netboot keeps the TFTP root as a link to the staged build, so move it away first"
    end

    # A fresh sibling of link for one build; Dir.mkdir refuses a path that is taken.
    def staged_path(link) = "#{link}.#{SecureRandom.hex(STAGED_HEX / 2)}"

    # Every sibling of link of staged_path's naming but keep.
    def stale_siblings(link, keep:)
      name = /\A#{Regexp.escape(File.basename(link))}\.\h{#{STAGED_HEX}}\z/
      Dir.children(File.dirname(link)).select { |child| name.match?(child) }
         .map { |child| File.join(File.dirname(link), child) }.reject { |path| path == keep }
    end

    # Copies each file digests names from from into to, at most the partition's size of
    # each, then checks the copy's SHA-256 against digests', so what the server reads is
    # what the build wrote, whatever changed in from meanwhile. A name that is missing, a
    # symbolic link or no regular file is refused.
    def copy(digests, from:, to:)
      digests.each do |name, sha256|
        target = File.join(to, name)
        FileUtils.mkdir_p(File.dirname(target))
        open_listed(from, name) do |input|
          File.open(target, File::WRONLY | File::CREAT | File::EXCL, 0o644) do |output|
            IO.copy_stream(input, output, BootPartition::MAX_FILE + 1)
          end
        end
        raise Error, "netboot: #{BootPartition::PARTITION}/#{name} differs from the build record; build it again" unless
          Digest::SHA256.file(target).hexdigest == sha256
      end
    end

    # Opens from's file name for the block, refusing one that is missing, a symbolic link
    # or no regular file; the open does not block, so a FIFO is refused, not waited on.
    # Only the open's errors are read as the file's; the block's pass.
    def open_listed(from, name)
      place = "#{BootPartition::PARTITION}/#{name}"
      input = begin
        NoFollow.open(File.join(from, name), File::RDONLY | File::NONBLOCK)
      rescue Errno::ENOENT
        raise Error, "netboot: #{place}, which the build record lists, is missing; build it again"
      rescue NoFollow::Link
        raise Error, "netboot: #{place} is a symbolic link, not the file the build wrote; build it again"
      end
      begin
        raise Error, "netboot: #{place} is not a regular file; build it again" unless input.stat.file?

        yield input
      ensure
        input.close
      end
    end

    def staged(link, directory, set)
      Staged.new(root: link, directory: directory, commit: set.source['commit'], dirty: set.source['dirty'],
                 kernel: set.digests.fetch(BootPartition::KERNEL))
    end

    # Copies each of sets into the queue's sets/, numbered from 1, and returns each set's
    # digests to its copy.
    def copy_sets(sets, queue)
      sets.each.with_index(1).to_h do |set, number|
        copy_of = File.join(queue, SETS, number.to_s)
        FileUtils.mkdir_p(copy_of)
        copy(set.digests, from: set.directory, to: copy_of)
        [set.digests, copy_of]
      end
    end

    # Removes link when it names queue, then queue; answers whether it removed the link and
    # the Withdrawal of a removal that failed (nil when none did). The link is removed
    # first, so a failure leaves no link naming a removed queue.
    def withdraw(link, queue)
      named = names?(link, queue)
      File.unlink(link) if named
      FileUtils.rm_r(queue) if File.exist?(queue)
      [named, nil]
    rescue SystemCallError => e
      left = named && File.symlink?(link)
      finish = [(['rm', link] if left), ['rm', '-r', queue]].compact.map { |words| shell_line(words) }
      [named && !left, Withdrawal.new("netboot: the queue could not be withdrawn (#{LineEscape.escape(e.message)}); " \
                                      "finish with: #{finish.join(' && ')}")]
    end

    # Whether link is a symbolic link naming queue, as swap writes it: the sibling's name.
    def names?(link, queue) = File.symlink?(link) && File.readlink(link) == File.basename(queue)

    # Points link at directory, its sibling, in one rename, over whatever link was.
    def swap(link, directory)
      temporary = "#{directory}.link"
      File.symlink(File.basename(directory), temporary)
      File.rename(temporary, link)
    ensure
      FileUtils.rm_f(temporary) if temporary && File.symlink?(temporary)
    end

    private_class_method :read_record, :check_directories, :check_link, :staged_path, :stale_siblings, :staged, :copy_sets,
                         :copy, :open_listed, :swap, :withdraw, :names?
  end
end
