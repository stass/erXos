# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/runner'
require_relative '../fixtures/generated_tree'

# The object records and handle tables on the host: the driver test/fixtures/handles_driver.c
# runs the fixed cases (a value used after its entry is taken again, an entry's retirement,
# the reuse order, the limit and the pool, every refusal of the lookup, the reap after the
# object's destroy, a creator's handle to another task's thread in a table of 1000 entries, and
# admission through hand-written plans, its lookups counted through the core's test hook),
# then replays every sequence of creates, dups, closes, destroys, reaps and the
# aging hook up to a fixed depth against a model. Each mutant below seeds a bug the core could
# have, and the driver must name it. liberx/backend/core/handles.c is the core under test.
class HandlesTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CORE = %w[liberx/backend/core/handles.c liberx/backend/core/grow_table.c].freeze
  DRIVER = 'test/fixtures/handles_driver.c'

  # The lookup with the entry's generation compared after the type (the design's seeded fault).
  LOOKUP_REST = <<~C
    \tconst erx_backend_admit_alternative_t *alternative;

    #ifdef ERX_BACKEND_HANDLES_TEST_HOOKS
    \terx_backend_handles_test_lookup();
    #endif
    \tif (entry == NULL || !entry_live(objects, entry))
    \t\treturn (ERX_ESTALE);
    \talternative = alternative_matching(alternatives, count, erx_backend_object_at(objects, entry->object - 1)->type);
    \tif (alternative == NULL)
    \t\treturn (ERX_ETYPE);
  C
  LOOKUP = "\tconst erx_backend_handle_entry_t *const entry = entry_step(handles, handle);\n#{LOOKUP_REST}".freeze
  LOOKUP_GENERATION_LAST = "\tconst erx_backend_handle_entry_t *const entry = entry_in_use(handles, handle);\n" \
                           "#{LOOKUP_REST}\tif (entry->generation != handle >> ERX_CAP_SLOT_BITS)\n\t\treturn (ERX_ESTALE);\n"
  # Admission's loop going on past a refusal (the design's seeded fault): the last field's status answers.
  ADMIT_LOOP = "\tfor (uint32_t at = 0; at < plan->count && status == ERX_OK; at++)\n"
  APPEND = <<~C
    \tentry_slot(handles, number - 1)->next_free = 0;
    \tif (handles->free_last == 0)
    \t\thandles->free_first = number;
    \telse
    \t\tentry_slot(handles, handles->free_last - 1)->next_free = number;
    \thandles->free_last = number;
  C
  PUSH_FRONT = <<~C
    \tentry_slot(handles, number - 1)->next_free = handles->free_first;
    \tif (handles->free_first == 0)
    \t\thandles->free_last = number;
    \thandles->free_first = number;
  C

  # name => [original, replacement, the driver's diagnostic]; each edits one place in handles.c.
  MUTANTS = {
    'the close not advancing the generation' => ["\tentry->generation++;\n", '', 'the old value names the new object'],
    'the generation compared after the type' => [LOOKUP, LOOKUP_GENERATION_LAST,
                                                 'a value whose entry another type took answers otherwise'],
    'a retired entry put back on the list' => ["\tif (entry->generation == ERX_BACKEND_HANDLE_GENERATION_LAST)\n\t\treturn;\n",
                                               '', 'a retired entry was taken again'],
    'a stale close counted' => ["\tif (entry_live(objects, entry)) {\n",
                                "\tif (erx_backend_object_live(erx_backend_object_at(objects, entry->object - 1))) {\n",
                                'the new object lost a holder'],
    'free entries taken newest first' => [APPEND, PUSH_FRONT, 'never-used entries were taken out of index order'],
    'the record generation compare removed' => ['record->generation == entry->object_generation', 'true',
                                                'a destroyed object\'s entry names the new one'],
    'the record retire removed' => ["\tif (record->generation == UINT32_MAX) {\n", "\tif (0) {\n",
                                    'a handle answers otherwise than the model'],
    'the limit not applied' => ["\treturn (capacity < handles->limit ? capacity : handles->limit);\n",
                                "\treturn (capacity);\n", 'a table of one entry gave another'],
    'a mapping ignored' => ["\treturn (record->handles == 0 && record->mappings == 0 && record->kept == 0);\n",
                          "\treturn (record->handles == 0 && record->kept == 0);\n", 'a mapped object went with its last handle'],
    'a keep ignored' => ["\treturn (record->handles == 0 && record->mappings == 0 && record->kept == 0);\n",
                       "\treturn (record->handles == 0 && record->mappings == 0);\n", 'a kept record went unreferenced'],
    'a reap that never runs' => ["\t\tif (entry->object != 0 && !entry_live(objects, entry))\n", "\t\tif (entry == NULL)\n",
                                 'a destroyed object\'s entry stayed taken'],
    'a reap that does not advance the generation' => [
      "\t\t\tentry_close(objects, handles, number, &freed, &index);\n",
      "\t\t\t{ (void)freed; (void)index; entry_slot(handles, number - 1)->object = 0; entry_append(handles, number); }\n",
      'a reaped entry\'s old value names the new object'
    ],
    'a freed record taken while retired' => ["\twhile (found < capacity && erx_backend_object_at(objects, found)->type != ERX_BACKEND_OBJECT_FREE)\n",
                                           "\twhile (found < capacity && erx_backend_object_live(erx_backend_object_at(objects, found)))\n",
                                           'a handle answers otherwise than the model'],
    # Admission's three seeded faults (docs/design-fiasco.md, "Verification").
    'the rights compare dropped' => ["\treturn ((held & needed) == needed);\n", "\t(void)held;\n\t(void)needed;\n\treturn (true);\n",
                                     'an entry without the right the plan names was admitted'],
    'the admission loop going on past a refusal' => [ADMIT_LOOP, ADMIT_LOOP.sub(' && status == ERX_OK', ''),
                                                     'a request whose first two arguments are refused answered ' \
                                                     'otherwise than the first\'s'],
  # The root's own budget set keyed on the budget a space is charged to, not on the caller being the root.
  'the root budget set given by the budget charged' => [
    'erx_kind_default_mask(caller_root(facts) ? ERX_KIND_FIASCO_ROOT_BUDGET :',
    'erx_kind_default_mask(facts->budget == 0 ? ERX_KIND_FIASCO_ROOT_BUDGET :',
    "a task's ERX_CAP_SELF charged to the root's budget is not that budget with ALLOC alone"
  ],
    'the null value admitted where the field does not admit it' => [
      "\tif (value == ERX_CAP_NULL && field->null) {\n", "\tif (value == ERX_CAP_NULL) {\n",
      'ERX_CAP_NULL was admitted where the field does not admit it'
    ]
  }.freeze

  def setup
    @directory = Dir.mktmpdir('erx-handles-')
    @runner = Erx::Runner.new(owner_root: @directory, log_dir: File.join(@directory, 'logs'))
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    raise Erx::Error, 'unsupported sanitizer' unless (sanitizers - %w[address undefined]).empty?

    @sanitizer_flags = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer']
  end

  def teardown
    FileUtils.remove_entry(@directory) if passed? && File.directory?(@directory)
  end

  def test_the_core_agrees_with_the_model
    assert_match(/^ok: [1-9][0-9]* checks$/, run_driver(build(File.join(ROOT, CORE.first), name: 'driver')))
  end

  MUTANTS.each do |name, (original, replacement, diagnostic)|
    define_method("test_the_driver_catches_#{name.tr(' ', '_')}") do
      assert_includes driver_failure(mutant(name, original, replacement)), diagnostic
    end
  end

  private

  def compiler = ENV.fetch('ERX_CLANG', 'clang')

  def build(core, name:)
    output = File.join(@directory, name.tr(' ', '-'))
    @runner.run([compiler, '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g', '-D_DARWIN_C_SOURCE',
                 '-D_GNU_SOURCE', '-DERX_BACKEND_HANDLES_TEST_HOOKS', *@sanitizer_flags, *Erx::Generated.include_flags(root: ROOT),
                 '-I', File.join(ROOT, 'include'), '-I', ROOT, core, File.join(ROOT, CORE.last), File.join(ROOT, DRIVER),
                 '-o', output],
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

  def mutant(name, original, replacement)
    source = File.read(File.join(ROOT, CORE.first))
    assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
    path = File.join(@directory, "#{name.tr(' ', '-')}.c")
    File.write(path, source.sub(original) { replacement })
    build(path, name: "mutant-#{name}")
  end
end
