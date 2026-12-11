# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'generated_abi'
require_relative 'manifest_frontend'
require_relative 'ram_ranges'

module Erx
  module Manifest
    # The root startup rule on Fiasco: a declared sanity check, not a proof. It compares
    # the manifest's numbers with the platform record's, so a wrong
    # fiasco_reserve shows at boot, when the root's pool falls short.
    module RootStartup
      module_function

      # The platform's declared memory. Without it no rule can be stated, so
      # nothing passes.
      def declared(platform)
        ram = begin
          RamRanges.bytes(RamRanges.read(platform['ram']))
        rescue Error => e
          raise Unsupported.new('the platform record states no RAM size and fiasco_reserve to check root startup ' \
                                "against: #{e.message}",
                                field: 'root_startup')
        end
        reserve = platform['fiasco_reserve']
        unless reserve.is_a?(Integer) && reserve.positive? && reserve < ram
          raise Unsupported.new('the platform record states no RAM size and fiasco_reserve to check root startup against',
                                field: 'root_startup')
        end
        { 'ram_bytes' => ram, 'fiasco_reserve' => reserve }.freeze
      end

      def check(loadable:, baseline:, root_memory:, platform:)
        if loadable + baseline > root_memory
          raise Invalid.new("the root's loadable segments and system_baseline exceed root_memory",
                            field: 'root_startup')
        end
        memory = declared(platform)
        return unless root_memory > memory.fetch('ram_bytes') - memory.fetch('fiasco_reserve')

        raise Invalid.new("root_memory exceeds RAM less fiasco_reserve on #{mib(memory.fetch('ram_bytes'))} of RAM",
                          field: 'root_startup')
      end

      # The archive rule, which the packer applies once it has written the archive. At
      # boot the root refuses unless the pool's free pages and its own image hold
      # root_memory (root_memory_fits in liberx/backend/fiasco/root.c). What sigma0 gives
      # the root is RAM less fiasco_reserve, less the archive, which bootstrap reserves
      # whole, less what the boot keeps besides (boot_kept). So the packer checks the
      # same inequality,
      #
      #   archive + root_memory <= RAM - fiasco_reserve - boot_kept,
      #
      # with boot_kept estimated from the platform record, the archive, the extents
      # bootstrap holds for Fiasco's kernel and sigma0 (loaded_bytes, which the packer
      # reads from the archive's own copies with ElfPlanner#kernel_extent) and the
      # devices' memory the manifest declares (dma_memory in the check's report). The estimate
      # errs high by a few hundred KiB (docs/design-fiasco.md, "The root startup
      # rule"), so an image this refuses fails at boot or comes within that margin of
      # failing. Every figure is in bytes; the platform's come from archive_machine.
      # An archive that fits returns the figures the rule derived (ArchiveRoom), which
      # the packer reports, so no comment has to copy them.
      def check_archive(archive_bytes:, root_memory:, dma_memory:, loaded_bytes:, ram_bytes:, fiasco_reserve:,
                        root_withheld:)
        kept = boot_kept(ram_bytes: ram_bytes, fiasco_reserve: fiasco_reserve, archive_bytes: archive_bytes,
                         root_withheld: root_withheld, dma_memory: dma_memory, loaded_bytes: loaded_bytes)
        room = ram_bytes - fiasco_reserve - kept
        short = archive_bytes + root_memory - room
        unless short.positive?
          return ArchiveRoom.new(archive_bytes: archive_bytes, root_memory: root_memory, loaded_bytes: loaded_bytes,
                                 kept_bytes: kept, archive_max_bytes: room - root_memory)
        end

        raise Invalid.new("the archive (#{mib(archive_bytes)}) and root_memory (#{mib(root_memory)}) exceed the " \
                          "#{mib(room)} this machine leaves them (RAM less fiasco_reserve and the #{mib(kept)} " \
                          "the boot keeps) by #{(short + 1023) / 1024} KiB",
                          field: 'root_startup')
      end

      # What check_archive derived for an archive that fits, in bytes: the archive, the
      # manifest's root_memory, the extents of the kernel and sigma0 it carries, what the
      # boot keeps besides the archive (boot_kept), and the largest archive this
      # root_memory leaves room for on the machine. The packer's report carries it as a
      # hash of those names, and the production image suite takes loaded_bytes from it.
      ArchiveRoom = Data.define(:archive_bytes, :root_memory, :loaded_bytes, :kept_bytes, :archive_max_bytes) do
        def to_h = super.transform_keys(&:to_s)
      end

      # The line the image build prints for a pack's report: the archive; the room
      # root_memory leaves it on the machine (the report's ArchiveRoom); root_memory and
      # how much of it the manifest's budgets promise (promised_memory in the check's
      # report); and what the boot keeps.
      def room_line(report)
        room = report.fetch('archive_room')
        promised = report.fetch('manifest').fetch('promised_memory')
        "archive #{mib(room.fetch('archive_bytes'))}, room for #{mib(room.fetch('archive_max_bytes'))} " \
          "beside root_memory #{mib(room.fetch('root_memory'))}, of which budgets promise #{mib(promised)}; " \
          "the boot keeps #{mib(room.fetch('kept_bytes'))}"
      end

      # The boot's side of check_archive. The root reports the pool's free pages and its
      # own image, what root_memory_fits counted; RAM less fiasco_reserve, the archive and
      # those is what this boot kept besides. Once a boot keeps more than boot_kept
      # estimates, the packer can pass an archive the root refuses, so the production
      # image suite holds its boots to the estimate. A report that leaves the boot keeping
      # less than the page index alone is no measurement, and is refused too. archive_bytes
      # is the archive in whole pages, as bootstrap reserves it, loaded_bytes the extents of
      # the kernel and sigma0 it carries, and dma_memory the manifest's devices' memory,
      # which sized the boot's contiguous pool. The failure is the
      # platform record's or the boot's, not the manifest's, so it is a plain Error.
      def check_boot(archive_bytes:, pool_pages:, image_bytes:, dma_memory:, loaded_bytes:, ram_bytes:,
                     fiasco_reserve:, root_withheld:)
        kept = ram_bytes - fiasco_reserve - archive_bytes - (pool_pages * PAGE_BYTES) - image_bytes
        estimate = boot_kept(ram_bytes: ram_bytes, fiasco_reserve: fiasco_reserve, archive_bytes: archive_bytes,
                             root_withheld: root_withheld, dma_memory: dma_memory, loaded_bytes: loaded_bytes)
        index = page_index_bytes((ram_bytes - fiasco_reserve - archive_bytes) / PAGE_BYTES)
        raise Error, "the root's report leaves the boot #{kept} bytes, less than the #{index} of the page index" if kept < index
        return if kept <= estimate

        raise Error, "the boot kept #{kept} bytes besides the archive, #{kept - estimate} more than the #{estimate} " \
                     "the packer counts: the platform record's root_withheld #{root_withheld} is too small, " \
                     'or Fiasco or liberx keeps more than it was measured to'
      end

      # The platform's figures check_archive and check_boot take, from the record as Pack
      # receives it (Erx::Platform#record, or a ProductionImage::Machine's, which states
      # that machine's RAM and fiasco_reserve): RAM, fiasco_reserve and root_withheld.
      # Erx::Platform refuses a record without root_withheld when it loads it; a record
      # that reaches here some other way without one packs no image. The record's machine
      # is the one board the rules check an image against; a board with less RAM is
      # refused at boot by the root (docs/design-fiasco.md, "The root startup rule").
      def archive_machine(platform)
        memory = declared(platform)
        withheld = platform['root_withheld']
        unless withheld.is_a?(Integer) && withheld.positive?
          raise Unsupported.new('the platform record states no root_withheld to check the archive against',
                                field: 'root_startup')
        end
        { ram_bytes: memory.fetch('ram_bytes'), fiasco_reserve: memory.fetch('fiasco_reserve'),
          root_withheld: withheld }
      end

      # What a boot keeps from RAM less fiasco_reserve besides the archive: the extents
      # bootstrap holds for Fiasco's kernel and sigma0 (loaded_bytes), the platform
      # record's root_withheld (the device tree, the handoff page, and the pool's object
      # table, the root's range table and its thread table), liberx's contiguous pool for
      # the devices' memory the manifest declares, and the pool's page index.
      def boot_kept(ram_bytes:, fiasco_reserve:, archive_bytes:, root_withheld:, dma_memory:, loaded_bytes:)
        loaded_bytes + root_withheld + contiguous_pool_bytes(dma_memory) +
          page_index_bytes((ram_bytes - fiasco_reserve - archive_bytes) / PAGE_BYTES)
      end

      # The contiguous pool the root takes for dma_memory bytes of devices' memory, as
      # erx_fiasco_contig_order (liberx/backend/fiasco/page_pool.c) sizes it: the
      # smallest power of two that holds them, at least CONTIGUOUS_POOL_MIN_BYTES. The
      # manifest check refuses more than CONTIGUOUS_POOL_MAX_BYTES, so a total past it
      # is the caller's error.
      def contiguous_pool_bytes(dma_memory)
        raise Error, "no contiguous pool holds #{dma_memory} bytes" unless
          dma_memory.between?(0, CONTIGUOUS_POOL_MAX_BYTES)

        [CONTIGUOUS_POOL_MIN_BYTES, 1 << (dma_memory - 1).bit_length].max
      end

      # A page and the contiguous pool's smallest and largest sizes, from the ABI
      # (page_size, fiasco_contig_order_min and fiasco_contig_order_max). The other is
      # liberx's own and copied: sizeof(erx_backend_vm_page_t)
      # (liberx/backend/core/vm_table.h, which vm_table.c asserts).
      PAGE_BYTES = ABI::Generated.constant('page_size')
      PAGE_INDEX_SLOT_BYTES = 16
      CONTIGUOUS_POOL_MIN_BYTES = 1 << ABI::Generated.constant('fiasco_contig_order_min')
      CONTIGUOUS_POOL_MAX_BYTES = 1 << ABI::Generated.constant('fiasco_contig_order_max')

      # erx_backend_vm_layout (liberx/backend/core/vm_table.c) sizes the index over the
      # pool's window alone: a table over a run, device registers, the contiguous pool or
      # the archive, takes no entry. The window lies in RAM less fiasco_reserve and the
      # archive, so sizing it over all of those pages never comes out smaller. Its loop doubles from one page of
      # slots to the smallest power of two at least twice the pages covered; the shift
      # finds that power directly.
      def page_index_bytes(pages_free)
        slots = 1 << ((2 * pages_free) - 1).bit_length
        [slots, PAGE_BYTES / PAGE_INDEX_SLOT_BYTES].max * PAGE_INDEX_SLOT_BYTES
      end

      def mib(bytes) = format('%.2f MiB', bytes / 1_048_576.0)
    end
  end
end
