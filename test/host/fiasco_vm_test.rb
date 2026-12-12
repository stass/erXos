# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/manifest'
require_relative '../../tools/lib/erx/native_memory'
require_relative '../../tools/lib/erx/runner'
require_relative '../fixtures/generated_tree'

# The Fiasco backend's page pool and the backends' range table, on the host: the driver
# test/fixtures/fiasco_vm_driver.c runs them exhaustively against a fake memory
# unit and a table of what each page should be. Each mutant below seeds a failure
# the design names, or the bug it would be, and the driver must catch it, which
# shows the driver reaches that code. liberx/backend/fiasco/page_pool.c,
# liberx/backend/core/vm_table.c and liberx/backend/fiasco/vm_rules.c are the
# cores under test.
class FiascoVmTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CORES = %w[liberx/backend/fiasco/page_pool.c liberx/backend/fiasco/charge_verdict.c liberx/backend/core/vm_table.c liberx/backend/core/grow_table.c
             liberx/backend/fiasco/vm_rules.c].freeze
  DRIVER = 'test/fixtures/fiasco_vm_driver.c'

  # Each edits exactly one place in its core, and the driver must name what is
  # wrong: name => [core, original, replacement, the driver's diagnostic].
  MUTANTS = {
    'a slice revoked by its pages' => ['vm_rules.c', "case ERX_FIASCO_VM_SLICE:\n\t\treturn (true);", "case ERX_FIASCO_VM_SLICE:\n\t\treturn (false);", %q(a revoke of one slice took the other's mapping of the same pages)],
    'a revoke that only forgets' => ['vm_table.c', 'effects->unmap(table->label, mapping->start, mapping->end - mapping->start, VM_RIGHTS_ALL);', '(void)effects;', %q(a revoked slice's mapping stayed)],
    'the sealed flag not read at the map' => ['vm_rules.c', 'return (object.sealed ? ERX_OK : ERX_EBUSY);', 'return (ERX_OK);', 'an unsealed paged object maps'],
    'a writable map without the write right' => ['vm_rules.c', 'return (ERX_HR_MAP | ERX_HR_READ | ERX_HR_WRITE);', 'return (ERX_HR_MAP | ERX_HR_READ);', %q(a map's need of WRITE is not its protection's)],
    'an executable map without the exec right' => ['vm_rules.c', 'return (ERX_HR_MAP | ERX_HR_READ | ERX_HR_EXEC);', 'return (ERX_HR_MAP | ERX_HR_READ);', %q(a map's need of EXEC is not its protection's)],
    'a paged object mapped writable' => ['vm_rules.c', 'if (prot == ERX_PROT_RW || (prot', 'if ((prot', 'a paged object maps writable'],
    'a copy into a paged object' => ['vm_rules.c', ' || dst.kind == ERX_FIASCO_VM_PAGED)', ')', 'a paged object takes a copy'],
    'a supply after the seal' => ['vm_rules.c', 'return (dst.sealed ? ERX_ERIGHTS : ERX_OK);', 'return (ERX_OK);', 'a sealed object takes a supply'],
    'code made outside the root' => ['vm_rules.c', '(flags & ERX_MEM_CODE) != 0 && !root', '(flags & ERX_MEM_CODE) != 0 && root', 'code made outside the root'],
    'a writable code flag' => ['vm_rules.c', '~(uint64_t)ERX_MEM_CODE', '~(uint64_t)(ERX_MEM_CODE | ERX_MEM_JIT)', 'a writable code flag accepted'],
    'a child of an unsealed object' => ['vm_rules.c', '(parent.kind == ERX_FIASCO_VM_PAGED && parent.sealed)', '(parent.kind == ERX_FIASCO_VM_PAGED)', 'a child of an object that may change accepted'],
    'a child of a child' => ['vm_rules.c', 'if (parent.kind != ERX_FIASCO_VM_SLICE && !(', 'if (parent.kind != ERX_FIASCO_VM_SLICE && parent.kind != ERX_FIASCO_VM_CHILD && !(', 'a child of an object that may change accepted'],
    'a child mapped to run' => ['vm_rules.c', '(prot & ~(uint32_t)ERX_PROT_RW) == 0 ? ERX_OK : ERX_ERIGHTS', 'ERX_OK', 'a map runs what may not run'],
    'a child range that wraps' => ['vm_rules.c', '__builtin_add_overflow(offset, size, &end) || end > parent_size', '(end = offset + size) > parent_size', 'a child whose range wraps'],
    'a child past its parent' => ['vm_rules.c', 'end > parent_size)', 'end > parent_size + ERX_PAGE_SIZE)', "a child past its parent's end"],
    'a copy from a jit object' => ['vm_rules.c', ' || object.kind == ERX_FIASCO_VM_JIT)', ')', 'a JIT object copied'],
    'a seal that skips the code cache' => ['vm_rules.c', '.coherent = object.code && !object.sealed', '.coherent = false', 'a code object sealed without making its pages coherent'],
    'a contiguous run past the first fit' => ['page_pool.c', 'if (free_run < pages)', 'if (free_run <= pages)', 'contig: first fit'],
    'a contiguous run over a held page' => ['page_pool.c', 'contig_held(pool, last) ? 0 : free_run + 1;', 'contig_held(pool, last) ? free_run + 1 : free_run + 1;', 'contig: first fit'],
    'a contiguous run past the limit' => ['page_pool.c', 'limit < pool->pages ? limit : pool->pages;', '((void)limit, pool->pages);', %q(contig: a limit below every page)],
    'a contiguous run past the pool' => ['page_pool.c', 'limit < pool->pages ? limit : pool->pages;', 'limit < ERX_FIASCO_CONTIG_PAGES ? limit : ERX_FIASCO_CONTIG_PAGES;', %q(contig: a run past a small pool's end)],
    'a contiguous run past the window end' => ['page_pool.c', '(span + 1) / ERX_PAGE_SIZE;', 'span / ERX_PAGE_SIZE + 1;', 'contig: the pages inside a window'],
    'a contiguous run below the window start' => ['page_pool.c', 'if (first > physical || last < physical)', 'if (first > last || last < physical)', 'contig: the pages inside a window'],
    'a device range given back not taken out' => ['page_pool.c', "\terx_backend_grow_table_move(&window->taken, at, at + 1, window->ntaken - at - 1);\n\twindow->ntaken--;\n", '', 'device window: a given-back range was not taken again'],
    'a device range one page too large for its gap' => ['page_pool.c', 'start - gap >= size)', 'start - gap + ERX_PAGE_SIZE >= size)', 'device window: ranges not placed first fit, apart'],
    'a run page past its end' => ['vm_table.c', 'addr < table->area_end ?', 'addr <= table->area_end ?', "an address past a run's end has a page"],
    'a request on a run admitted' => ['vm_table.c', "\tif (table->over_run)\n\t\treturn (ERX_EINVAL);\n", '', 'a request on a run was not refused'],
    'every error a refusal' => ['charge_verdict.c', 'status == refusal ? ERX_FIASCO_CHARGE_REFUSED', 'status == refusal || status < 0 ? ERX_FIASCO_CHARGE_REFUSED', "a status other than the quota's refusal passed for one"],
    'a misaligned sigma0 map with a stale map failure refused' => ['charge_verdict.c', 'library == ERX_FIASCO_SIGMA0_IPC_FAILED && error', 'error', "a misaligned request passed for the quota's refusal"],
    'a sigma0 refusal of an unheld range taken for a defect' => ['charge_verdict.c', "\tif (library == ERX_FIASCO_SIGMA0_UNHELD)\n\t\treturn (ERX_FIASCO_CHARGE_UNHELD);\n", '', "sigma0's refusal of a range it does not hold was not one"],
    'every failed call of a sigma0 map refused' => ['charge_verdict.c', 'error == ERX_FIASCO_IPC_RECEIVE_MAP_FAILED', 'error != 0', "an IPC failure other than the receive's map failure passed for the quota's refusal"],
    'write with execute admitted' => ['vm_table.c', "\t\tdefault:\n\t\t\treturn (ERX_EINVAL);", "\t\tdefault:\n\t\t\tplan->target = ERX_BACKEND_PAGE_RX;\n\t\t\tbreak;", 'a protection that is not one passed'],
    'zeroing skipped' => ['page_pool.c', "\tbzero((void *)page, ERX_PAGE_SIZE);\n", '', 'a taken page is not zero'],
    'a take not counted' => ['page_pool.c', "\tpool->held_pages++;\n", '', 'a take did not count the page as held'],
    'a put not counted' => ['page_pool.c', "\t\tpool->held_pages--;\n", "\t\t;\n", 'a put did not take the page off the held count'],
    'the count wraps' => ['page_pool.c', "\tif (pool->held_pages > 0)\n", '', 'the held count wrapped'],
    'protect takes a fresh page' => ['vm_table.c', "\tif (steps.take)\n\t\twindow = effects->take(addr);\n\tif (steps.map != ERX_PROT_NONE)\n", "\tif (steps.take || steps.map != ERX_PROT_NONE)\n\t\twindow = effects->take(addr);\n\tif (steps.map != ERX_PROT_NONE)\n", 'a raise over a mapping of a different page'],
    'wrong window page' => ['vm_table.c', 'effects->map(table->label, window, addr, steps.map) != 0', 'effects->map(table->label, steps.take ? window : window + ERX_PAGE_SIZE, addr, steps.map) != 0', 'a page lost its contents'],
    'pool check removed' => ['vm_table.c', "\tif (plan.pages_needed > effects->free_pages())\n\t\treturn (ERX_ENOMEM);\n", '', "the call's result differs"],
    'plan applied page by page' => ['vm_table.c', "\tif (plan.pages_needed > effects->free_pages())\n\t\treturn (ERX_ENOMEM);\n", "\tif (plan.pages_needed > effects->free_pages()) {\n\t\tplan.end = plan.start + ERX_PAGE_SIZE;\n\t\tapply_plan(table, effects, &plan);\n\t\treturn (ERX_ENOMEM);\n\t}\n", 'a refused call changed something'],
    'commit on access change removed' => ['vm_table.c', '[ERX_BACKEND_PAGE_RW] = { .take = true, .map = ERX_PROT_RW, .after = ERX_BACKEND_PAGE_RW }', '[ERX_BACKEND_PAGE_RW] = { .after = ERX_BACKEND_PAGE_UNCOMMITTED }', 'a page has the wrong rights'],
    'the drop step skipped' => ['vm_table.c', '.drop = VM_RIGHT_W, .map = ERX_PROT_RX,', '.map = ERX_PROT_RX,', 'a page writable and executable at once'],
    'a raise made as a fresh map' => ['vm_table.c', "\t\teffects->raise(table->label, window, addr, steps.map);", "\t\t(void)effects->map(table->label, window, addr, steps.map);", 'a map over a present entry'],
    'a raise without its map' => ['vm_table.c', '[ERX_BACKEND_PAGE_R] = { .map = ERX_PROT_R, .after = ERX_BACKEND_PAGE_R }', '[ERX_BACKEND_PAGE_R] = { .after = ERX_BACKEND_PAGE_R }', 'a page has the wrong rights'],
    'page given back still mapped' => ['vm_table.c', "[ERX_BACKEND_PAGE_RX] = {\n\t\t[ERX_BACKEND_PAGE_UNCOMMITTED] = { .drop = VM_RIGHTS_ALL, .give_back = true,", "[ERX_BACKEND_PAGE_RX] = {\n\t\t[ERX_BACKEND_PAGE_UNCOMMITTED] = { .give_back = true,", 'a page given back while still mapped'],
    'probe run left with a hole' => ['vm_table.c', "\t\t\ttable->pages[hole] = table->pages[next];\n\t\t\thole = next;\n", '', 'a page has the wrong rights'],
    'adjacent runs do not merge' => ['vm_table.c', 'const bool joins_before = after > 0 && run_at(table, after - 1)->end == start;', 'const bool joins_before = false;', 'a fixed reserve inside a run changed the count'],
    'reserve keeps the runs it replaces' => ['vm_table.c', "\t\tranges_remove(table, plan->start, plan->end);\n", "\t\tif (plan->op == ERX_BACKEND_VM_RELEASE)\n\t\t\tranges_remove(table, plan->start, plan->end);\n", 'a fixed reserve inside a run changed the count'],
    'reserve keeps the pages it replaces' => ['vm_table.c', "\terror = pages_move(table, effects, plan->start, plan->end, plan->target);\n", "\terror = plan->op == ERX_BACKEND_VM_RESERVE ? 0 : pages_move(table, effects, plan->start, plan->end, plan->target);\n", "the pool's count does not add up"],
    'a refused call left undone' => ['vm_table.c', '(void)pages_walk(table, effects, start, refused, target, page_unmap_fresh);', '(void)pages_walk(table, effects, refused, refused, target, page_unmap_fresh);', 'a page has the wrong rights'],
    'the fresh mark not stamped' => ['vm_table.c', '(uint64_t)steps.after | ((uint64_t)fresh << VM_FRESH_SHIFT);', '(uint64_t)steps.after;', 'a page has the wrong rights'],
    'a raise over no access taken for no fresh map' => ['vm_table.c', 'return (before == ERX_BACKEND_PAGE_NONE ? VM_FRESH_RIGHTS : VM_FRESH_NOT);', 'return (VM_FRESH_NOT);', 'a raise where no page is mapped'],
    'rights over no access taken for a commit' => ['vm_table.c', 'return (before == ERX_BACKEND_PAGE_NONE ? VM_FRESH_RIGHTS : VM_FRESH_NOT);', 'return (before == ERX_BACKEND_PAGE_NONE ? VM_FRESH_COMMITTED : VM_FRESH_NOT);', 'a page lost its contents'],
    'a refused object map keeps its maps' => ['vm_table.c', "\t\t\tif (done != 0)\n\t\t\t\teffects->unmap(table->label, addr, done, VM_RIGHTS_ALL);\n", '', 'a refused object map left a page mapped'],
    'a splitting release takes no room' => ['vm_table.c', "\tif (request->op == ERX_BACKEND_VM_RELEASE && ranges_split(table, plan->start, end)) {\n", "\tif (false) {\n", "a run written outside the table's room"],
    'a reserve takes no room' => ['vm_table.c', "\treturn (plan_one_more_run(table, plan));\n", "\treturn (0);\n", "a run written outside the table's room"],
    'a refused room ignored' => ['vm_table.c', "\terror = erx_backend_grow_table_room(&table->runs, plan.runs_room);\n\tif (error != 0)\n\t\treturn (error);\n", "\t(void)erx_backend_grow_table_room(&table->runs, plan.runs_room);\n", 'a reserve passed with the table full'],
    'the overlap check removed' => ['vm_table.c', ' || mappings_meet(table, addr, end))', ')', 'a map over a present entry'],
    'the release decrement removed' => ['vm_table.c', "\t\teffects->unmapped(gone.object);\n", '', 'a release over a mapping left it'],
    'a release that cuts a mapping admitted' => ['vm_table.c', "\tif (request->op == ERX_BACKEND_VM_RELEASE && mappings_cut(table, plan->start, end))\n\t\treturn (ERX_EINVAL);\n", '', 'a call against a mapping answered wrong'],
    'a release over a hole refused' => ['vm_table.c', "\tif (request->op == ERX_BACKEND_VM_PROTECT && !range_reserved(table, plan->start, end))\n", "\tif ((request->op == ERX_BACKEND_VM_PROTECT || request->op == ERX_BACKEND_VM_RELEASE) && !range_reserved(table, plan->start, end))\n", "the call's result differs"],
    'a commit over a mapping admitted' => ['vm_table.c', "(request->op == ERX_BACKEND_VM_COMMIT || request->op == ERX_BACKEND_VM_DECOMMIT) &&", "request->op == ERX_BACKEND_VM_DECOMMIT &&", 'a map over a present entry'],
    'the index ignores the label' => ['vm_table.c', "\treturn (addr | table->label);\n", "\t(void)table;\n\treturn (addr);\n", 'two tables share a page'],
    'an alias over a committed page admitted' => ['vm_table.c', 'count_takes(table, addr, end, ERX_BACKEND_PAGE_RW) != size / ERX_PAGE_SIZE || mappings_meet', 'mappings_meet', 'a map over a present entry'],
    'an alias of addresses not reserved admitted' => ['vm_table.c', "\tif (!range_reserved(table, addr, end) || __builtin_add_overflow(object->area_start, offset, &first))\n", "\tif (__builtin_add_overflow(object->area_start, offset, &first))\n", 'a bad alias passed'],
    'clearing leaves the pages' => ['vm_table.c', "\t\terx_backend_vm_shed(table, effects, &piece);\n", "\t\t(void)effects, table->nranges--;\n", 'clearing one table reached'],
    'a piece past the cap' => ['vm_table.c', 'last->end - max_pages * ERX_PAGE_SIZE', 'last->end - (max_pages + 1) * ERX_PAGE_SIZE', "a piece is not the last run's last pages"],
    'a cut mapping dropped whole' => ['vm_table.c', "\t\tcut->end = piece->start;\n", "\t\t(void)cut;\n", 'an unmap of nothing'],
    'a cut tail left mapped' => ['vm_table.c', "\t\teffects->unmap(table->label, piece->start, cut->end - piece->start, VM_RIGHTS_ALL);\n\t\tcut->end", "\t\tcut->end", 'a shed left a page of its piece mapped'],
    'a flexpage one page past its run' => ['vm_rules.c', 'while (end - addr < UINT64_C(1) << order)', 'while (end - addr + ERX_PAGE_SIZE < UINT64_C(1) << order)', "a flexpage past its run's end"],
    'an unmap run one page too long' => ['vm_table.c', "\tif (run_rights != 0)\n\t\teffects->unmap(table->label, run_start, run_end - run_start, run_rights);\n}", "\tif (run_rights != 0)\n\t\teffects->unmap(table->label, run_start, run_end - run_start + ERX_PAGE_SIZE, run_rights);\n}", 'an unmap of nothing'],
    'a page given back before its unmap' => ['vm_table.c', "\tpages_drop(table, effects, start, end, target);\n\t(void)pages_walk(table, effects, start, end, target, page_move);\n", "\t(void)pages_walk(table, effects, start, end, target, page_move);\n\tpages_drop(table, effects, start, end, target);\n", 'a map over a present entry'],
    'unmaps page by page' => ['vm_table.c', "\t\t\tif (drop != 0 && drop == run_rights && addr == run_end) {", "\t\t\tif (false) {", 'a munmap took other than its fewest flexpages'],
    'an unmap run across a page that keeps its rights' => ['vm_table.c', 'drop != 0 && drop == run_rights && addr == run_end', 'run_rights != 0 && addr == run_end', 'an unmap of nothing'],
    'a free range too small accepted' => ['vm_table.c', 'if (gap <= range->start && range->start - gap >= size) {', 'if (gap <= range->start && range->start - gap > 0) {', 'a non-fixed reserve landed wrong'],
    'program sharing off' => ['vm_rules.c', "segment->mem_size != segment->file_size)\n\t\treturn (false);", "segment->mem_size != segment->file_size || true)\n\t\treturn (false);", 'a start copied other than the data segment'],
    'a writable program segment shared' => ['vm_rules.c', '(segment->prot != ERX_PROT_R && segment->prot != ERX_PROT_RX) || ', '', 'a writable program segment shared'],
    'a program segment shared over a nonzero tail' => ['vm_rules.c', "\t\tif (file[at] != 0)\n", "\t\tif (file[at] != 0 && at >= page_end)\n", 'a program segment shared over a nonzero tail'],
  }.freeze
  MEMORY_ERRORS = ['a splitting release takes no room', 'a reserve takes no room'].freeze

  def setup
    @directory = Dir.mktmpdir('erx-fiasco-vm-')
    @runner = Erx::Runner.new(owner_root: @directory, log_dir: File.join(@directory, 'logs'))
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    raise Erx::Error, 'unsupported sanitizer' unless (sanitizers - %w[address undefined]).empty?

    @sanitizer_flags = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer']
  end

  def teardown
    FileUtils.remove_entry(@directory) if passed? && File.directory?(@directory)
  end

  # The root sizes its contiguous pool by erx_fiasco_contig_order and the packer counts
  # it by Manifest::RootStartup.contiguous_pool_bytes; the two agree on every total the
  # driver prints, and both refuse what no pool holds.
  def test_the_pool_order_agrees_with_the_packer
    output = run_driver(build(CORES.map { |core| File.join(ROOT, core) }, name: 'driver'))
    pools = output.scan(/^contig pool (\d+) (\d+)$/).map { |pair| pair.map { |value| Integer(value) } }
    assert_equal 12, pools.size, output
    pools.each do |total, pool|
      expected = total > Erx::Manifest::RootStartup::CONTIGUOUS_POOL_MAX_BYTES ? 0 : Erx::Manifest::RootStartup.contiguous_pool_bytes(total)
      assert_equal expected, pool, total
    end
  end

  def test_the_cores_agree_with_both_models
    output = run_driver(build(CORES.map { |core| File.join(ROOT, core) }, name: 'driver'))
    assert_match(/^exhaustive: [1-9][0-9]* calls$/, output)
    assert_match(/^random: seed [0-9]+, 20000 calls$/, output)
    assert_match(/^ok: [1-9][0-9]* checks$/, output)
  end

  MUTANTS.each do |name, (core, original, replacement, diagnostic)|
    define_method("test_the_driver_catches_#{name.tr(' ', '_')}") do
      assert_named driver_failure(mutant(name, core, original, replacement)), name, diagnostic
    end
  end

  # What the gate's native_memory suite judges a transcript by, without a guest.
  def test_a_failed_case_fails_at_once_and_names_itself
    verify = Erx::NativeMemory.case_point('refusals').fetch(:verify)
    verify.call("erx: memory: refusals ok\r\n".b)
    error = assert_raises(Erx::Error) { verify.call("erx: memory: refusals FAILED\r\n".b) }
    assert_includes error.message, 'refusals FAILED'
  end

  def test_the_transcript_runs_every_case_between_the_pool_counts
    names = Erx::NativeMemory.checkpoints.map { |point| point.fetch(:name) }
    expected = ['memory-pool-before', *Erx::NativeMemory::CASES.map { |name| "memory-#{name}" }, 'memory-pool-after',
                'memory-pool_count_steady', 'memory-done']
    assert_equal expected, names.last(expected.size)
  end

  def test_a_pool_count_must_be_a_positive_number
    verify = Erx::NativeMemory.pool_point('after').fetch(:verify)
    verify.call("erx: memory: pool after 121164\r\n".b)
    assert_raises(Erx::Error) { verify.call("erx: memory: pool after 0\r\n".b) }
  end

  private

  # Under a sanitizer, a mutant whose bug is a memory error is named first by the
  # sanitizer's report, which counts as the driver naming it.
  SANITIZER_REPORT = /AddressSanitizer|runtime error:/

  def assert_named(output, name, diagnostic)
    return if !@sanitizer_flags.empty? && MEMORY_ERRORS.include?(name) && output.match?(SANITIZER_REPORT)

    assert_includes output, diagnostic
  end

  def compiler = ENV.fetch('ERX_CLANG', 'clang')

  def build(cores, name:)
    output = File.join(@directory, name.tr(' ', '-'))
    @runner.run([compiler, '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g', '-D_DARWIN_C_SOURCE', '-D_GNU_SOURCE',
                 *@sanitizer_flags, *Erx::Generated.include_flags(root: ROOT),
                 '-I', File.join(ROOT, 'include'), '-I', ROOT, *cores,
                 File.join(ROOT, DRIVER), '-o', output],
                name: "compile-#{name.tr(' ', '-')}", deadline: 60)
    output
  end

  def run_driver(driver)
    File.read(@runner.run([driver], name: 'run-driver', deadline: 120).fetch('log'))
  end

  # What the driver said as it failed; a driver that passes fails the test.
  def driver_failure(driver)
    output = run_driver(driver)
    flunk("the driver missed this: #{output}")
  rescue Erx::CommandError => e
    File.read(e.result.fetch('log'))
  end

  def mutant(name, core, original, replacement)
    source = File.read(File.join(ROOT, CORES.find { |path_in_tree| File.basename(path_in_tree) == core }))
    assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
    path = File.join(@directory, "#{name.tr(' ', '-')}-#{core}")
    File.write(path, source.sub(original) { replacement })
    others = CORES.reject { |path_in_tree| File.basename(path_in_tree) == core }.map { |other| File.join(ROOT, other) }
    build([path, *others], name: "mutant-#{name}")
  end
end
