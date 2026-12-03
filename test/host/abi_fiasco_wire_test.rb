# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../../tools/lib/erx/native_root'
require_relative '../fixtures/generated_tree'

# The Fiasco wire's dispatch runs its own row's plan (docs/design-fiasco.md,
# "The dispatch runs its own row's plan"): the emitted wire.c is read back,
# and for every member of `wire fiasco_call` its dispatch case must reach an
# entry that checks the caller by a plan whose caller, words, alternatives,
# rights and null flags are that member's row, before it admits anything,
# admits by that plan exactly when the row has capability fields, and calls
# that member's body with one admitted argument of the row's type per
# capability field, in order.
class AbiFiascoWireTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  EMITTER = File.join(ROOT, 'tools/lib/erx/abi_emit_fiasco_wire.rb')
  GENERATED = 'liberx/backend/fiasco/generated'
  # The seed: every row is emitted with the plan (caller and arguments) of the member after it.
  SEED = ['rows = wire.members.map { |member| Row.new(schema: schema, wire: wire, member: member) }',
          'rows = wire.members.zip(wire.members.rotate).map { |member, following| ' \
          'Row.new(schema: schema, wire: wire, member: member.with(caller: following.caller, ' \
          'arguments: following.arguments)) }'].freeze
  # The seed: every entry admits before it checks the caller, so a task's call of a
  # root member would answer admission's refusal, not ERX_ENOTSUP.
  LATE_CHECK = ["'{', *locals, '', *check, *admit,", "'{', *locals, '', *admit, *check,"].freeze

  Plan = Data.define(:caller, :fields)
  Entry = Data.define(:request, :plan, :admitted, :checked_first, :body, :arguments)

  def setup
    @schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT))
    @wire = @schema.wires.fetch('fiasco_call')
  end

  def test_every_entry_runs_its_own_rows_plan_and_body
    assert_equal [], mismatches(Erx::ABI::FiascoWireEmitter.outputs(@schema))
  end

  def test_an_entry_with_the_next_members_plan_fails_at_the_first_member
    refute_nil File.read(EMITTER)[SEED.first], 'the seed no longer applies'
    first, = mismatches(seeded_outputs)
    refute_nil first, 'the seeded emitter passed'
    assert_equal @wire.members.first.name, first.first
  end

  def test_an_entry_checking_the_caller_after_admission_fails_at_the_first_member_with_arguments
    refute_nil File.read(EMITTER)[LATE_CHECK.first], 'the seed no longer applies'
    first, = mismatches(seeded_outputs(LATE_CHECK))
    refute_nil first, 'the seeded emitter passed'
    assert_equal @wire.members.find { |member| member.arguments.any? }.name, first.first
  end

  # The root compiles wire.c with these flags once D1 links it.
  def test_wire_c_compiles_with_the_roots_flags
    compiler = ENV.fetch('ERX_CLANG', 'clang')
    source = File.join(Erx::Generated::OUTPUT, GENERATED, 'wire.c')
    output, status = Open3.capture2e(compiler, *Erx::NativeRoot::FLAGS, '-fsyntax-only', source, chdir: ROOT, stdin_data: '')
    assert status.success?, output
  end

  # An owner takes a record only from an argument whose entry names one: the
  # emitted record accessors give the record's index for an entry's record, and
  # NULL for an absent argument and for every reserved value, the root's or any
  # task's ERX_CAP_SELF (its own space, its budget, its home group, which reach a
  # record through no entry), the calling thread and an own thread, never index 0.
  RECORD_DRIVER = <<~C
    int
    main(void)
    {
    	const erx_fiasco_arg_group_t group = { .admitted = { .named = ERX_BACKEND_NAMED_RECORD, .index = 7, .entry = 3 } };
    	const erx_fiasco_arg_group_t absent = { .admitted = { .named = ERX_BACKEND_NAMED_NOTHING } };
    	const erx_fiasco_arg_group_t home = { .admitted = { .named = ERX_BACKEND_NAMED_RECORD, .index = 5 } };
    	const erx_fiasco_arg_space_t root_space = { .admitted = { .named = ERX_BACKEND_NAMED_ROOT_SPACE } };
    	const erx_fiasco_arg_space_t own_space = { .admitted = { .named = ERX_BACKEND_NAMED_RECORD, .index = 4 } };
    	const erx_fiasco_arg_budget_t root_budget = { .admitted = { .named = ERX_BACKEND_NAMED_ROOT_BUDGET } };
    	const erx_fiasco_arg_budget_t own_budget = { .admitted = { .named = ERX_BACKEND_NAMED_RECORD, .index = 6 } };
    	const erx_fiasco_arg_thread_t own = { .admitted = { .named = ERX_BACKEND_NAMED_OWN_THREAD, .index = 2 } };
    	const erx_fiasco_arg_object_t calling = { .admitted = { .named = ERX_BACKEND_NAMED_CALLING_THREAD } };
    	const uint32_t *const named = erx_fiasco_arg_group_record(&group);

    	return (named == NULL || *named != 7 || erx_fiasco_arg_group_record(&absent) != NULL ||
    	    erx_fiasco_arg_group_record(&home) != NULL || erx_fiasco_arg_space_record(&own_space) != NULL ||
    	    erx_fiasco_arg_budget_record(&own_budget) != NULL ||
    	    erx_fiasco_arg_space_record(&root_space) != NULL || erx_fiasco_arg_budget_record(&root_budget) != NULL ||
    	    erx_fiasco_arg_thread_record(&own) != NULL || erx_fiasco_arg_object_record(&calling) != NULL);
    }
  C

  def test_a_record_accessor_gives_a_record_only_for_an_argument_that_names_one
    source = File.read(File.join(Erx::Generated::OUTPUT, GENERATED, 'wire.c'))
    accessors = source.scan(/^const uint32_t \*\nerx_fiasco_arg_\w+_record\(.*?\n\}\n/m)
    refute_empty accessors, 'wire.c defines no record accessor'
    Dir.mktmpdir('erx-fiasco-record-') do |directory|
      File.write(File.join(directory, 'driver.c'),
                 ['#include <stddef.h>', '#include <stdint.h>', '#include "liberx/backend/core/handles.h"',
                  "#include \"#{GENERATED}/wire_admitted.h\"", "#include \"#{GENERATED}/wire_impl.h\"",
                  *accessors, RECORD_DRIVER].join("\n"))
      program = File.join(directory, 'driver')
      output, status = Open3.capture2e(ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-Wall', '-Werror',
                                       *Erx::Generated.include_flags(root: ROOT), '-I', File.join(ROOT, 'include'),
                                       '-I', ROOT, '-o', program, File.join(directory, 'driver.c'), stdin_data: '')
      assert status.success?, output
      output, status = Open3.capture2e(program, stdin_data: '')
      assert status.success?, "a record accessor gave a record for an argument that names none: #{output}"
    end
  end

  # A request that is not whole words would lose its tail to the decoder's word count.
  def test_a_request_that_is_not_whole_words_is_refused
    member = @wire.members.first
    short = member.request.dup.tap { |layout| layout.size = member.request.size + 4 }
    error = assert_raises(Erx::Error) do
      Erx::ABI::FiascoWireEmitter::Row.new(schema: @schema, wire: @wire, member: member.with(request: short))
    end
    assert_match(/not whole words/, error.message)
  end

  # A body cannot reach past admission (docs/design-fiasco.md, "What a body can reach"): a
  # body file as the root compiles it fails to build with a body that hands a memory
  # argument to an effect taking a space, ends an object by its record's index, reads a
  # capability field's word from its request, turns a request word into a task index or an
  # own thread's, calls a task-side call that takes a raw handle (which in the root names the
  # root's own table), maps a device page, or hands a page to the root's page pool; unchanged,
  # each builds.
  BODY_SEEDS = {
    'a memory argument where a space belongs' =>
      ['body_memory.c',
       "int seeded(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_memory_t *mem);\n" \
       "int\nseeded(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_memory_t *mem)\n{\n" \
       "\treturn (erx_fiasco_task_stop_body(caller, mem, 0));\n}\n", /incompatible pointer types/],
    'an object end by its index' =>
      ['body_memory.c', "void seeded(void);\nvoid\nseeded(void)\n{\n\terx_fiasco_object_end(3);\n}\n",
       /undeclared function 'erx_fiasco_object_end'/],
    "a capability field's word read from the request" =>
      ['body_memory.c',
       "uint64_t seeded(const erx_fiasco_mem_create_view_t *request);\n" \
       "uint64_t\nseeded(const erx_fiasco_mem_create_view_t *request)\n{\n\treturn (request->budget.raw);\n}\n",
       /no member named 'budget'/],
    'a request word mapped into a task as its index' =>
      ['body_time.c',
       "int seeded(const erx_fiasco_image_slice_view_t *request);\n" \
       "int\nseeded(const erx_fiasco_image_slice_view_t *request)\n{\n" \
       "\treturn (erx_fiasco_time_page_map((uint32_t)request->first));\n}\n",
       /undeclared function 'erx_fiasco_time_page_map'/],
    "a task's capability by a request word" =>
      ['body_thread.c',
       "uint64_t seeded(const erx_fiasco_image_slice_view_t *request);\n" \
       "uint64_t\nseeded(const erx_fiasco_image_slice_view_t *request)\n{\n" \
       "\treturn (erx_fiasco_task_cap((uint32_t)request->first));\n}\n",
       /undeclared function 'erx_fiasco_task_cap'/],
    "an image slice of a request word's entry" =>
      ['body_image.c',
       "int seeded(const erx_fiasco_image_slice_view_t *request, uint32_t *object);\n" \
       "int\nseeded(const erx_fiasco_image_slice_view_t *request, uint32_t *object)\n{\n" \
       "\treturn (erx_fiasco_slice_image((uint32_t)request->first, object));\n}\n",
       /undeclared function 'erx_fiasco_slice_image'/],
    "a task-side call on the root's own table by a request word" =>
      ['body_handle.c',
       "int seeded(const erx_fiasco_image_slice_view_t *request, uint64_t *copy);\n" \
       "int\nseeded(const erx_fiasco_image_slice_view_t *request, uint64_t *copy)\n{\n" \
       "\treturn (erx_cap_dup(request->first, 0, copy));\n}\n",
       /undeclared function 'erx_cap_dup'/],
    "a range call on the root's own space by a request word" =>
      ['body_vm.c',
       "int seeded(const erx_fiasco_image_slice_view_t *request);\n" \
       "int\nseeded(const erx_fiasco_image_slice_view_t *request)\n{\n" \
       "\treturn (erx_vm_release(request->first, 0, 0));\n}\n",
       /undeclared function 'erx_vm_release'/],
    'a device page mapped into the root at a request word' =>
      ['body_vm.c',
       "int seeded(const erx_fiasco_image_slice_view_t *request, uintptr_t *window);\n" \
       "int\nseeded(const erx_fiasco_image_slice_view_t *request, uintptr_t *window)\n{\n" \
       "\treturn (erx_fiasco_vm_device_page(request->first, window));\n}\n",
       /undeclared function 'erx_fiasco_vm_device_page'/],
    "a request word taken as an own thread's index" =>
      ['body_time.c',
       "bool seeded(const erx_fiasco_image_slice_view_t *request, uint32_t *index);\n" \
       "bool\nseeded(const erx_fiasco_image_slice_view_t *request, uint32_t *index)\n{\n" \
       "\treturn (erx_fiasco_thread_handle_index(request->first, index));\n}\n",
       /undeclared function 'erx_fiasco_thread_handle_index'/],
    "a request word handed to the root's page pool as a page" =>
      ['body_vm.c',
       "void seeded(const erx_fiasco_image_slice_view_t *request);\n" \
       "void\nseeded(const erx_fiasco_image_slice_view_t *request)\n{\n" \
       "\terx_fiasco_vm_records.give((uintptr_t)request->first);\n}\n",
       /undeclared identifier 'erx_fiasco_vm_records'/]
  }.freeze

  def test_a_body_reaches_no_record_but_through_an_admitted_argument
    BODY_SEEDS.values.map(&:first).uniq.each { |body| assert_empty compile_body(body, ''), "#{body} does not build as it is" }
    built = BODY_SEEDS.reject { |_, (body, seed, error)| compile_body(body, seed).match?(error) }.keys
    assert_empty built, "a body file built with each of these"
  end

  private

  # The compiler's errors for the body file with text appended, as the root compiles it; empty when it builds.
  def compile_body(body, text)
    fiasco = Erx::Fiasco.new(root: ROOT, runner: nil, compiler: '')
    headers = fiasco.user_include_directories.flat_map { |path| ['-isystem', path] }
    Dir.mktmpdir('erx-fiasco-body-') do |directory|
      source = File.join(directory, body)
      File.write(source, File.read(File.join(ROOT, 'liberx/backend/fiasco', body)) + text)
      output, status = Open3.capture2e(ENV.fetch('ERX_CLANG', 'clang'), *Erx::NativeRoot::FLAGS, *headers, '-fsyntax-only',
                                       source, chdir: ROOT, stdin_data: '')
      status.success? ? '' : output
    end
  end

  def seeded_outputs(seed = SEED)
    Dir.mktmpdir('erx-fiasco-wire-') do |directory|
      seeded = File.read(EMITTER).sub(seed.first) { seed.last }
                   .gsub(/^require_relative '(\w+)'$/) { "require #{File.join(ROOT, 'tools/lib/erx', Regexp.last_match(1)).dump}" }
      File.write(File.join(directory, 'seeded.rb'), seeded)
      script = <<~RUBY
        require #{File.join(ROOT, 'tools/lib/erx/abi_model').dump}
        require #{File.join(ROOT, 'tools/lib/erx/abi_source').dump}
        load #{File.join(directory, 'seeded.rb').dump}
        schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: #{ROOT.dump}))
        print Marshal.dump(Erx::ABI::FiascoWireEmitter.outputs(schema))
      RUBY
      output, errors, status = Open3.capture3(RbConfig.ruby, '-e', script, stdin_data: '', binmode: true)
      assert status.success?, errors
      Marshal.load(output)
    end
  end

  # The members whose emitted path does not match their row, in wire order:
  # [member, what differs].
  def mismatches(outputs)
    source = outputs.fetch("#{GENERATED}/wire.c")
    dispatch = cases(source, 'erx_fiasco_wire_dispatch', /case (\w+):\n\t\treturn \((\w+)\(caller, words, reply\)\);/)
    words = cases(outputs.fetch("#{GENERATED}/wire.h"), 'erx_fiasco_wire_words', /case (\w+):[^\n]*\n\t\treturn \((\d+)\);/)
    entries = entries(source)
    plans = plans(source)
    @wire.members.filter_map do |member|
      problem = member_problem(member, dispatch: dispatch, words: words, entries: entries, plans: plans)
      [member.name, problem] if problem
    end
  end

  def member_problem(member, dispatch:, words:, entries:, plans:)
    count = member.request.size / 8
    return "words #{words[constant(member)]}, not #{count}" unless words[constant(member)] == count.to_s

    entry = entries[dispatch[constant(member)]] or return 'no dispatch case reaches an entry'
    return "body #{entry.body}" unless entry.body == "erx_fiasco_body_#{member.name}"
    return "request #{entry.request}" unless entry.request == "#{member.request.name}_t"

    plan = plans[entry.plan] or return "no caller check by a defined plan (#{entry.plan.inspect})"
    return 'caller checked after admission' unless entry.checked_first
    return "admits by #{entry.admitted.inspect}" unless entry.admitted == (member.arguments.empty? ? nil : entry.plan)
    return "caller #{plan.caller}" unless plan.caller == "ERX_BACKEND_CALLER_#{member.caller.upcase}"
    return "plan fields #{plan.fields}" unless plan.fields == member.arguments.map { |argument| field_of(argument) }

    expected = member.arguments.each_with_index.map { |argument, index| [argument_type(argument), index] }
    "body arguments #{entry.arguments}" unless entry.arguments == expected
  end

  def constant(member)
    prefix = @schema.types.fetch('fiasco_call').members.key?(member.name) ? 'ERX_FIASCO_CALL_' : 'ERX_CALL_'
    "#{prefix}#{member.name.upcase}"
  end

  # A field as the plan should hold it: word, null, and [type, rights mask] per alternative.
  def field_of(argument)
    alternatives = argument.capability.alternatives.map { |choice| [choice.object, choice.rights] }
    [argument.offset / 8, argument.capability.null, alternatives]
  end

  def argument_type(argument)
    alternatives = argument.capability.alternatives
    single = alternatives.size == 1 && alternatives.first.object != 'any'
    "erx_fiasco_arg_#{single ? alternatives.first.object : 'object'}_t"
  end

  def cases(source, function, pattern)
    body = source[/^#{function}\(.*?^\}/m] or flunk("no #{function}")
    body.scan(pattern).to_h
  end

  def entries(source)
    source.scan(/^static int\n(wire_\w+)\(const erx_fiasco_caller_t \*caller.*?\n\{\n(.*?)^\}/m).to_h do |name, body|
      request = body[/^\t(\w+) request;$/, 1]
      plan = body[/^\tif \((\w+)\.caller == ERX_BACKEND_CALLER_ROOT && !erx_fiasco_caller_root\(caller\)\)\n\t\treturn \(ERX_ENOTSUP\);$/, 1]
      admitted = body[/erx_fiasco_object_admit\(caller,\s+&(\w+),\s+words,/, 1]
      checked_first = admitted.nil? || body.index('erx_fiasco_caller_root').to_i < body.index('erx_fiasco_object_admit')
      call, called = body.match(/return \((\w+)\(caller, &view,(.*?)reply\)\);/m)&.captures
      arguments = called.to_s.scan(/&\(const (\w+)\)\{ \.admitted = admitted\[(\d+)\] \}/).map { |type, index| [type, index.to_i] }
      [name, Entry.new(request: request, plan: plan, admitted: admitted, checked_first: checked_first, body: call,
                              arguments: arguments)]
    end
  end

  def plans(source)
    alternatives = arrays(source, 'erx_backend_admit_alternative_t', /\{ \.type = (\w+), \.rights = ([^}]+?) \}/)
                   .transform_values { |rows| rows.map { |type, rights| [object_of(type), rights_of(rights)] } }
    fields = arrays(source, 'erx_backend_admit_field_t',
                    /\{ \.word = (\d+), \.null = (true|false), \.count = (\d+), \.alternatives = (\w+) \}/)
    source.scan(/^static const erx_backend_admit_plan_t (\w+) = \{\n\t\.caller = (\w+), \.count = (\d+), \.fields = (\w+)\n\};/)
          .to_h do |name, caller, count, table|
      rows = fields.fetch(table, []).map do |word, null, many, choices|
        listed = alternatives.fetch(choices)
        [word.to_i, null == 'true', listed.size == many.to_i ? listed : :count_differs]
      end
      [name, Plan.new(caller: caller, fields: rows.size == count.to_i ? rows : :count_differs)]
    end
  end

  def arrays(source, type, pattern)
    source.scan(/^static const #{type} (\w+)\[\] = \{\n(.*?)^\};/m).to_h { |name, rows| [name, rows.scan(pattern)] }
  end

  def object_of(type) = type == 'ERX_BACKEND_TYPE_ANY' ? 'any' : type.delete_prefix('ERX_K_').downcase

  # The mask a rights expression names, read through the ABI's own rights.
  def rights_of(expression)
    return 0 if expression == 'UINT32_C(0)'

    expression.split(' | ').sum { |name| @schema.rights.fetch(name.delete_prefix('ERX_HR_').downcase) }
  end
end
