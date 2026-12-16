# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'

# erx_abi_layout, the typed codec of the fixed wire_le layouts (docs/design-abi.md,
# "Layouts in Erlang"), and the name/2 and value/2 of erx_abi_enums it decodes and
# encodes enum and flags fields through, compiled on stock's compiler (ERX_ERLC) and run
# on its emulator (ERX_ERL). A sample schema holds every shape the codec knows; on it the
# module decodes known bytes to the expected map and back, and refuses each value a
# layout does not admit. Then every fixed wire_le layout of the tree's ABI file
# round-trips bytes built from its declaration, and refuses, for each of its fields and
# padding runs, an enum value no member holds, a flags bit its type does not declare, a
# combination its allow line does not list, a scalar past its range, bytes that differ
# from their fixed value, a padding byte that is not zero, and bytes of the wrong size.
# The C reader's encoder writes back, byte for byte, every such layout's sample its
# decoder read, and every bits field's word that C's setters write from a sample of its
# ranges' values, erx_abi_layout encodes from the same values and decodes back to them.
# Seeded faults in the generated code (the padding check, the enum check, the flags
# mask, the scalar's range, the fixed value's comparison, the unnamed-bit check and each
# bound of a bits range dropped) must each fail the sample's expression, and a range read
# one bit narrower must fail the comparison with C.
class AbiLayoutTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  ENUMS_PATH = 'erlang/apps/erx/src/generated/erx_abi_enums.erl'

  SAMPLE = <<~ABI
    enum sample_kind u8
      value low 1
      value high 7
    flags sample_flags u8
      bit ready 0
      bit wide 2
    flags sample_mode u16
      bit on 0
      bit locked 1
      allow 0,1,3
    scalar sample_count u32 range 1 9
    bytes sample_magic 4 value 6e616d65
    layout sample_part wire_le 4 8
      field kind sample_kind 0
      padding 1 3
      field value i32 4
    layout sample wire_le 8 40
      field flags sample_flags 0
      field tag i8 1
      field mode sample_mode 2
      field count sample_count 4
      field address u64 8
      field name sample_magic 16
      field words u16 20 count 2
      field parts sample_part 24 count 2
    layout sample_word wire_le 4 8
      field control u32 0
        bits ready 0 0
        bits kind 4 9
      field base u32 4
        bits address 4 31 shift 4
  ABI

  # The sample's bytes and their map; the part's value is -2 and the tag -1.
  SAMPLE_CHECKS = <<~ERLANG
    Part = <<7, 0, 0, 0, 254, 255, 255, 255>>,
    Bytes = <<5, 255, 3, 0, 9, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 128, "name", 1, 2, 3, 4,
              Part/binary, 1, 0, 0, 0, 0, 0, 0, 0>>,
    Map = \#{flags => [ready, wide], tag => -1, mode => [locked, on], count => 9,
            address => 16#8000000000000001, name => <<"name">>, words => [16#201, 16#403],
            parts => [\#{kind => high, value => -2}, \#{kind => low, value => 0}]},
    {ok, Map} = erx_abi_layout:decode(sample, Bytes),
    Bytes = erx_abi_layout:encode(sample, Map),
    Put = fun(Offset, Byte) -> <<Head:Offset/binary, _, Tail/binary>> = Bytes, <<Head/binary, Byte, Tail/binary>> end,
    {error, {sample_flags, 2}} = erx_abi_layout:decode(sample, Put(0, 2)),
    {error, {sample_mode, 2}} = erx_abi_layout:decode(sample, Put(2, 2)),
    {error, {sample_mode, 4}} = erx_abi_layout:decode(sample, Put(2, 4)),
    {error, {sample_kind, 0}} = erx_abi_layout:decode(sample, Put(32, 0)),
    {error, {sample_count, 10}} = erx_abi_layout:decode(sample, Put(4, 10)),
    {error, {sample_count, 0}} = erx_abi_layout:decode(sample, Put(4, 0)),
    {error, {sample_magic, <<"Name">>}} = erx_abi_layout:decode(sample, Put(16, $N)),
    {error, {padding, sample_part}} = erx_abi_layout:decode(sample, Put(26, 1)),
    {error, {size, sample}} = erx_abi_layout:decode(sample, <<Bytes/binary, 0>>),
    {error, {size, sample}} = erx_abi_layout:decode(sample, binary:part(Bytes, 0, 39)),
    Refused = fun(F) -> try F() of _ -> accepted catch error:_ -> refused end end,
    [refused = Refused(fun() -> erx_abi_layout:encode(sample, maps:merge(Map, Bad)) end)
     || Bad <- [\#{flags => [bogus]}, \#{mode => [locked]}, \#{tag => 128}, \#{tag => -129},
                \#{count => 10}, \#{name => <<"Name">>}, \#{words => [1]},
                \#{parts => [\#{kind => middle, value => 0}, \#{kind => low, value => 0}]}]],
    Word = <<16#31, 16#02, 0, 0, 16#50, 16#34, 16#12, 0>>,
    WordMap = \#{control => \#{ready => 1, kind => 16#23}, base => \#{address => 16#123450}},
    {ok, WordMap} = erx_abi_layout:decode(sample_word, Word),
    Word = erx_abi_layout:encode(sample_word, WordMap),
    PutWord = fun(Offset, Byte) -> <<Head:Offset/binary, _, Tail/binary>> = Word, <<Head/binary, Byte, Tail/binary>> end,
    {error, {padding, sample_word}} = erx_abi_layout:decode(sample_word, PutWord(0, 16#33)),
    {error, {padding, sample_word}} = erx_abi_layout:decode(sample_word, PutWord(4, 16#58)),
    {ok, \#{control := \#{ready := 1, kind := 16#2f}}} = erx_abi_layout:decode(sample_word, PutWord(0, 16#f1)),
    [refused = Refused(fun() -> erx_abi_layout:encode(sample_word, maps:merge(WordMap, Bad)) end)
     || Bad <- [\#{control => \#{ready => 2, kind => 0}}, \#{control => \#{ready => 0, kind => 64}},
                \#{control => \#{ready => -1, kind => 0}}, \#{control => \#{ready => 1}},
                \#{base => \#{address => 16#123458}}, \#{base => \#{address => 1 bsl 32}}]],
    KeyError = fun(F) -> try F() of _ -> accepted catch error:Reason -> Reason end end,
    {key, sample, extra} = KeyError(fun() -> erx_abi_layout:encode(sample, Map\#{extra => 1}) end),
    Parts = [\#{kind => high, value => -2, extra => 1}, \#{kind => low, value => 0}],
    {key, sample_part, extra} = KeyError(fun() -> erx_abi_layout:encode(sample, Map\#{parts := Parts}) end),
    {key, sample_word, extra} =
        KeyError(fun() -> erx_abi_layout:encode(sample_word, WordMap\#{base := \#{address => 0, extra => 0}}) end),
    io:format("layout ok~n"), halt(0).
  ERLANG

  # Each seeded fault drops one check from the generated code; the sample's
  # expression must then fail.
  SEEDS = [
    ['padding(sample_part, Padding1),', ''],
    ['coded(sample_kind, Kind)', 'Kind'],
    ['Value band bnot 5 =:= 0', 'true'],
    ['Value =< Maximum', 'true'],
    ['fixed(_Type, Expected, Expected) ->', 'fixed(_Type, Expected, _Bytes) ->'],
    ['unnamed(sample_word, Control, 16#fffffc0e),', ''],
    ['Value band ((1 bsl Shift) - 1) =:= 0', 'true'],
    ['Value bsr Shift =< Mask', 'true'],
    ['Value >= 0, Value band ((1 bsl Shift) - 1)', 'Value band ((1 bsl Shift) - 1)'],
    ['[Key | _] -> fail({key, Layout, Key})', '[_ | _] -> ok']
  ].freeze

  def schema(body)
    text = "abi 1\n#{body}"
    declarations = Erx::ABI::Syntax.parse(text, path: 'abi/erx_abi.txt')
    source = Erx::ABI::SourceSet.new(declarations: declarations.freeze,
                                    inputs: { 'abi/erx_abi.txt' => text.freeze }.freeze).freeze
    Erx::ABI::Model.validate(source)
  end

  def test_the_sample_decodes_encodes_and_refuses
    output, status = run_generated(schema(SAMPLE), SAMPLE_CHECKS)
    assert status.success?, output
    assert_includes output, 'layout ok'
  end

  def test_each_seeded_fault_fails_the_sample
    SEEDS.each do |fault|
      output, status = run_generated(schema(SAMPLE), SAMPLE_CHECKS, fault: fault)
      refute status.success?, "#{fault.first}: the sample passed:\n#{output}"
    end
  end

  # Bits ranges have a map only in a single plain integer field; the generator refuses
  # them on an array or on an enum, flags or scalar field rather than drop them.
  def test_bits_only_of_a_single_integer_field
    { 'array' => "layout sample_words wire_le 4 8\n  field words u32 0 count 2\n    bits low 0 3\n",
      'scalar' => "scalar sample_count u32 range 1 9\nlayout sample_counted wire_le 4 4\n" \
                  "  field count sample_count 0\n    bits low 0 3\n" }.each do |kind, body|
      error = assert_raises(Erx::ABI::SchemaError, kind) { layout_module(schema(body)) }
      assert_match(/holds bits only of a single integer field/, error.message, kind)
    end
  end

  # A field whose variable is one the generated code binds itself would compile to a
  # clause that matches its own map against the field; the generator refuses it.
  def test_a_field_named_as_the_code_s_own_variable_is_refused
    error = assert_raises(Erx::ABI::SchemaError) do
      layout_module(schema("layout sample_fields wire_le 4 4\n  field fields u32 0\n"))
    end
    assert_match(/the variable Fields is the generated code's own/, error.message)
  end

  # Each bits range's largest value, shift included, is a macro of erx_abi.hrl that a
  # guard may name, so no module writes a range's bound by hand.
  def test_each_bits_range_s_largest_value_is_a_macro
    header = Erx::ABI::ErlangEmitter.outputs(schema(SAMPLE)).fetch('erlang/apps/erx/include/generated/erx_abi.hrl')
    assert_includes header, '-define(ERX_SAMPLE_WORD_CONTROL_READY_MAX, 1).'
    assert_includes header, '-define(ERX_SAMPLE_WORD_CONTROL_KIND_MAX, 63).'
    assert_includes header, "-define(ERX_SAMPLE_WORD_BASE_ADDRESS_MAX, #{0xfffffff0})."
  end

  def test_generated_output_is_ascii_and_declares_each_layout_as_a_type
    text = layout_module(schema(SAMPLE))
    assert text.ascii_only?
    assert_includes text, "-type sample_part() ::\n    \#{kind := erx_abi_enums:sample_kind(),\n      value := i32()}."
    assert_includes Erx::ABI::ErlangEmitter.outputs(schema(SAMPLE)).fetch(ENUMS_PATH),
                    "-type 'sample_mode'() :: ['locked' | 'on']."
  end

  def test_every_wire_layout_of_the_abi_round_trips_and_refuses_bad_values
    model = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT, architecture: 'aarch64'))
    layouts = model.type_order.map { |name| model.types.fetch(name) }
                   .select { |type| type.is_a?(Erx::ABI::Layout) && type.storage == 'wire_le' && !type.tail }
    cases = layouts.flat_map { |layout| Samples.cases(layout) }
    Dir.mktmpdir('erx-abi-layout-cases-') do |work|
      file = File.join(work, 'cases.terms')
      File.write(file, cases.join)
      expression = <<~ERLANG
        {ok, Cases} = file:consult("#{file}"),
        Wrong = [{Layout, Expected, Got}
                 || {Layout, Bytes, Expected} <- Cases,
                    Got <- [case erx_abi_layout:decode(Layout, Bytes) of
                                {ok, Map} when Expected =:= ok -> erx_abi_layout:encode(Layout, Map) =:= Bytes;
                                Other -> Other
                            end],
                    Got =/= true, Got =/= Expected],
        io:format("~b cases, wrong: ~p~n", [length(Cases), Wrong]),
        halt(case Wrong of [] -> 0; _ -> 1 end).
      ERLANG
      output, status = run_generated(model, expression)
      assert status.success?, output
      assert_match(/#{cases.size} cases, wrong: \[\]/, output)
    end
  end

  # The C reader's encoder is its decoder's inverse: every sample of a layout it encodes,
  # decoded, encodes to the same bytes and no byte past them, and an encode into too short a
  # buffer is refused. The layouts are found here, not by the reader's own filter, so a filter
  # that dropped one fails the test instead of shrinking it: each fixed wire_le layout but the
  # device records, the layouts of each file that holds a marked layout.
  def test_every_wire_layout_of_the_abi_encodes_in_c_what_it_decodes
    model = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT, architecture: 'aarch64'))
    formats = model.marks.layouts.map { |marked| marked.layout.line.path }.uniq
    layouts = model.types.values.select do |type|
      type.is_a?(Erx::ABI::Layout) && type.storage == 'wire_le' && !type.tail && !formats.include?(type.line.path)
    end
    assert_equal layouts.map(&:name).sort, Erx::ABI::CEmitter.wire_encoded_layouts(model).map(&:name).sort
    program = "#include <stdio.h>\n#include <string.h>\n#include \"erx/abi_reader.h\"\n\nint\nmain(void)\n{\n" \
              "\tint wrong = 0;\n\n#{layouts.map { |layout| encode_check(layout) }.join}" \
              "\tprintf(\"%d layouts, %d wrong\\n\", #{layouts.size}, wrong);\n\treturn (wrong != 0);\n}\n"
    Dir.mktmpdir('erx-abi-encode-') do |work|
      include_dir = File.join(work, 'include/erx')
      FileUtils.mkdir_p(include_dir)
      File.write(File.join(include_dir, 'abi.h'), Erx::ABI::CEmitter.header(model))
      File.write(File.join(include_dir, 'abi_reader.h'), Erx::ABI::CEmitter.reader_header(model))
      File.write(File.join(work, 'reader.c'),
                 Erx::ABI::CEmitter.prefix_source(model) + Erx::ABI::CReaderEmitter.source(model))
      File.write(File.join(work, 'main.c'), program)
      output, status = Open3.capture2e('gtimeout', '-k', '10', '120', 'clang', '-std=c17', '-Wall', '-Wextra',
                                       '-Werror', '-I', File.join(work, 'include'), '-I', File.join(ROOT, 'include'),
                                       '-o', File.join(work, 'encode'), File.join(work, 'reader.c'),
                                       File.join(work, 'main.c'), stdin_data: '')
      assert status.success?, output
      output, status = Open3.capture2e(File.join(work, 'encode'), stdin_data: '')
      assert status.success?, output
      assert_match(/#{layouts.size} layouts, 0 wrong/, output)
    end
  end

  # One layout's check in the encoder's program: its sample decoded, then encoded into
  # a buffer one byte longer, which must hold the sample and leave the last byte alone.
  # Every bits range of the ABI's fixed wire_le layouts, against C's accessors: C's
  # setters write each range's value into a zero word and its getters read the values
  # back, and erx_abi_layout encodes the same values to the same words and decodes those
  # words to the same values. A decoder whose one range read is a bit narrower, a seeded
  # off-by-one width, must fail the comparison for that range's layout.
  def test_every_bits_field_of_the_abi_codes_the_words_c_sets
    model = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT, architecture: 'aarch64'))
    layouts = BitsSamples.layouts(model)
    refute_empty layouts
    words = c_bits_words(model, layouts)
    output, status = run_bits_cases(model, layouts, words)
    assert status.success?, output
    assert_match(/#{layouts.size} layouts, wrong: \[\]/, output)
    output, status = run_bits_cases(model, layouts, words, fault: NARROWER_READ)
    refute status.success?, "a range one bit narrower passed:\n#{output}"
    assert_match(/wrong: \[\{erx_msg_item,/, output)
  end

  # The fixed wire_le layouts with bits fields and, for each of their ranges, a value with
  # the range's top bit set, so a range one bit too narrow loses it.
  # erx_msg_item's type range, bits 32 to 39, read as seven bits.
  NARROWER_READ = ['type => (Desc bsr 32) band 16#ff,', 'type => (Desc bsr 32) band 16#7f,'].freeze

  module BitsSamples
    PATTERN = 0x9e37_79b9_7f4a_7c15

    module_function

    def layouts(model)
      model.type_order.map { |name| model.types.fetch(name) }.select do |type|
        type.is_a?(Erx::ABI::Layout) && type.storage == 'wire_le' && !type.tail && !fields(type).empty?
      end
    end

    def fields(layout) = layout.fields.reject { |field| field.bits.empty? }

    # A range row's sample value.
    def value(range)
      width = range.fetch(:high) - range.fetch(:low) + 1
      (((PATTERN >> range.fetch(:low)) | (1 << (width - 1))) & ((1 << width) - 1)) << range.fetch(:shift)
    end

    def values_term(field) = "\#{#{field.bits.map { |range| "'#{range.fetch(:name)}' => #{value(range)}" }.join(', ')}}"
  end

  # Each bits field's word, as C's setters make it from the samples' values, by layout and
  # field name; C's getters must read every value back.
  def c_bits_words(model, layouts)
    checks = layouts.flat_map do |layout|
      BitsSamples.fields(layout).map do |field|
        type = Erx::ABI::CEmitter.c_type(field.type)
        prefix = "#{Erx::ABI::CEmitter.name(layout.name)}_#{field.name}"
        ranges = field.bits.map do |bits|
          value = Erx::ABI::CEmitter.unsigned_literal(BitsSamples.value(bits), field.type.integer.bits)
          "\t\tif (!#{prefix}_#{bits.fetch(:name)}_set(&word, #{value}))\n\t\t\twrong++;\n"
        end
        gets = field.bits.map do |bits|
          value = Erx::ABI::CEmitter.unsigned_literal(BitsSamples.value(bits), field.type.integer.bits)
          "\t\tif (#{prefix}_#{bits.fetch(:name)}_get(word) != #{value})\n\t\t\twrong++;\n"
        end
        "\t{\n\t\t#{type} word = 0;\n\n#{ranges.join}#{gets.join}" \
          "\t\tprintf(\"#{layout.name} #{field.name} %\" PRIu64 \"\\n\", (uint64_t)word);\n\t}\n"
      end
    end
    program = "#include <inttypes.h>\n#include <stdio.h>\n#include \"erx/abi.h\"\n\nint\nmain(void)\n{\n" \
              "\tint wrong = 0;\n\n#{checks.join}\treturn (wrong != 0);\n}\n"
    Dir.mktmpdir('erx-abi-bits-') do |work|
      include_dir = File.join(work, 'include/erx')
      FileUtils.mkdir_p(include_dir)
      File.write(File.join(include_dir, 'abi.h'), Erx::ABI::CEmitter.header(model))
      File.write(File.join(work, 'main.c'), program)
      output, status = Open3.capture2e('gtimeout', '-k', '10', '120', 'clang', '-std=c17', '-Wall', '-Wextra',
                                       '-Werror', '-I', File.join(work, 'include'), '-I', File.join(ROOT, 'include'),
                                       '-o', File.join(work, 'bits'), File.join(work, 'main.c'), stdin_data: '')
      assert status.success?, output
      output, status = Open3.capture2e(File.join(work, 'bits'), stdin_data: '')
      assert status.success?, output
      output.lines.to_h { |line| line.split.then { |layout, field, word| [[layout, field], Integer(word)] } }
    end
  end

  # Runs every case on the model's codec, with a fault seeded if one is given: the layout's
  # sample with its bits fields set to the samples' values encodes each field to C's word
  # and decodes back to the same map.
  def run_bits_cases(model, layouts, words, fault: nil)
    Dir.mktmpdir('erx-abi-bits-cases-') do |work|
      file = File.join(work, 'cases.terms')
      terms = layouts.map do |layout|
        fields = BitsSamples.fields(layout).map do |field|
          "{'#{field.name}', #{field.offset}, #{field.type.integer.bits}, #{BitsSamples.values_term(field)}, " \
            "#{words.fetch([layout.name, field.name])}}"
        end
        "{'#{layout.name}', <<#{Samples.sample(layout).bytes.join(',')}>>, [#{fields.join(', ')}]}.\n"
      end
      File.write(file, terms.join)
      expression = <<~ERLANG
        {ok, Cases} = file:consult("#{file}"),
        Check = fun({Layout, Sample, Fields}) ->
                    {ok, Map} = erx_abi_layout:decode(Layout, Sample),
                    Set = maps:merge(Map, maps:from_list([{Field, Values} || {Field, _, _, Values, _} <- Fields])),
                    Bytes = erx_abi_layout:encode(Layout, Set),
                    Words = [{Field, Word} || {Field, Offset, Bits, _, _} <- Fields,
                                              <<_:Offset/binary, Word:Bits/little, _/binary>> <- [Bytes]],
                    Expected = [{Field, CWord} || {Field, _, _, _, CWord} <- Fields],
                    case {Words, erx_abi_layout:decode(Layout, Bytes)} of
                        {Expected, {ok, Set}} -> [];
                        Other -> [{Layout, Expected, Other}]
                    end
                end,
        Wrong = lists:flatmap(fun(Case) ->
                                  try Check(Case) catch Class:Reason -> [{element(1, Case), Class, Reason}] end
                              end, Cases),
        io:format("~b layouts, wrong: ~p~n", [length(Cases), Wrong]),
        halt(case Wrong of [] -> 0; _ -> 1 end).
      ERLANG
      run_generated(model, expression, fault: fault)
    end
  end

  def encode_check(layout)
    prefix = Erx::ABI::CEmitter.name(layout.name)
    <<~C
      	{
      		static const uint8_t in[] = { #{Samples.sample(layout).bytes.join(', ')} };
      		uint8_t out[sizeof(in) + 1];
      		#{Erx::ABI::CEmitter.c_type(layout)} value;

      		memset(out, 0xa5, sizeof(out));
      		if (!#{prefix}_decode(in, sizeof(in), &value) || !#{prefix}_encode(&value, out, sizeof(in)) ||
      		    memcmp(in, out, sizeof(in)) != 0 || out[sizeof(in)] != 0xa5 ||
      		    #{prefix}_encode(&value, out, sizeof(in) - 1)) {
      			printf("wrong: %s\\n", "#{layout.name}");
      			wrong++;
      		}
      	}
    C
  end

  # Bytes for one layout built from its declaration: its sample, every field at a value
  # its type admits, and its refused variants, one per enum or flags field and padding run.
  module Samples
    module_function

    def cases(layout)
      bytes = sample(layout)
      refused = layout.fields.filter_map { |field| refused_field(layout, bytes, field) } +
                layout.padding.map { |offset, _size| term(layout, poke(bytes, offset, "\x01"), "{error, {padding, '#{layout.name}'}}") }
      [term(layout, bytes, 'ok'),
       term(layout, bytes + "\x00", "{error, {size, '#{layout.name}'}}"),
       *refused]
    end

    def term(layout, bytes, expected) = "{'#{layout.name}', <<#{bytes.bytes.join(',')}>>, #{expected}}.\n"

    def poke(bytes, offset, value) = bytes.dup.tap { |copy| copy[offset, value.bytesize] = value }

    def sample(layout)
      bytes = "\x00".b * layout.size
      layout.fields.each { |field| bytes = poke(bytes, field.offset, field_bytes(field)) }
      bytes
    end

    def field_bytes(field) = ([element_bytes(field)] * (field.count || 1)).join

    def element_bytes(field)
      case field.type
      in Erx::ABI::Layout then sample(field.type)
      in Erx::ABI::EnumType then integer_bytes(admitted(field.type), field.type.size)
      in Erx::ABI::ScalarType then integer_bytes(field.type.maximum, field.type.size)
      in Erx::ABI::BytesType if field.type.fixed then field.type.fixed.b
      in Erx::ABI::BytesType then (1..field.type.size).map(&:chr).join.b
      in Erx::ABI::IntegerType if !field.bits.empty? then integer_bytes(pattern(field) & named(field), field.type.size)
      else integer_bytes(pattern(field), field.type.size)
      end
    end

    def admitted(type)
      return type.allowed.max if type.allowed

      type.flags ? type.mask : type.members.values.max
    end

    def integer_bytes(value, size) = [value].pack('Q<').byteslice(0, size)

    # An integer field's sample value: its bytes count up from its offset.
    def pattern(field) = (1..field.type.size).sum { |index| ((field.offset + index) % 256) << (8 * (index - 1)) }

    # The bits a field's ranges name; any other bit of a bits field is padding.
    def named(field)
      field.bits.map { |range| ((1 << (range.fetch(:high) - range.fetch(:low) + 1)) - 1) << range.fetch(:low) }.reduce(0, :|)
    end

    # The field's first element at a value its type does not admit, with the error
    # decode/2 gives for it; nil for a field whose type admits every value.
    def refused_field(layout, bytes, field)
      type = field.type
      case type
      in Erx::ABI::BytesType if type.fixed
        wrong = (type.fixed.getbyte(0) ^ 0xff).chr + type.fixed.b[1..]
        term(layout, poke(bytes, field.offset, wrong), "{error, {'#{type.name}', <<#{wrong.bytes.join(',')}>>}}")
      in Erx::ABI::EnumType | Erx::ABI::ScalarType
        value = type.is_a?(Erx::ABI::ScalarType) ? type.maximum + 1 : refused_value(type)
        return nil unless value && value < 1 << (type.size * 8)

        term(layout, poke(bytes, field.offset, integer_bytes(value, type.size)), "{error, {'#{type.name}', #{value}}}")
      in Erx::ABI::IntegerType if !field.bits.empty?
        unnamed = ((1 << (type.size * 8)) - 1) & ~named(field)
        return nil if unnamed.zero?

        value = (pattern(field) & named(field)) | (unnamed & -unnamed)
        term(layout, poke(bytes, field.offset, integer_bytes(value, type.size)), "{error, {padding, '#{layout.name}'}}")
      else nil
      end
    end

    def refused_value(type)
      limit = 1 << (type.size * 8)
      if type.allowed
        (0...limit).find { |value| value & ~type.mask == 0 && !type.allowed.include?(value) } ||
          (0...limit).find { |value| value & ~type.mask != 0 }
      elsif type.flags
        (0...(type.size * 8)).map { |bit| 1 << bit }.find { |bit| (bit & type.mask).zero? }
      else
        (0...limit).find { |value| !type.members.value?(value) }
      end
    end
  end

  # encode/2 builds each layout's bytes into a binary of the layout's own size: an
  # unsized first segment makes the construction an append, which leaves the result in
  # a binary about twice its size (at least 256 bytes), and every holder of the result
  # keeps that much. The size is the declaration's, the bytes its sample's.
  def test_every_wire_layout_of_the_abi_encodes_into_a_binary_of_its_own_size
    layouts = abi_wire_layouts
    output, status = run_generated(abi_model, own_size_expression(layouts))
    assert status.success?, output
    assert_match(/#{layouts.size} encoded, oversized: \[\]/, output)
  end

  # Seeded fault: the comprehension that builds erx_regs' gpr, left unsized as the first
  # segment, grows the result and must fail the check above.
  def test_the_own_size_check_catches_a_growing_first_segment
    fault = ['|| Element <- count(Gpr, 31) >>):248/binary,', '|| Element <- count(Gpr, 31) >>)/binary,']
    output, status = run_generated(abi_model, own_size_expression(abi_wire_layouts), fault: fault)
    refute status.success?, output
    assert_match(/erx_regs/, output)
  end

  private

  def abi_model = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: ROOT, architecture: 'aarch64'))

  def abi_wire_layouts
    abi_model.then do |model|
      model.type_order.map { |name| model.types.fetch(name) }
           .select { |type| type.is_a?(Erx::ABI::Layout) && type.storage == 'wire_le' && !type.tail }
    end
  end

  # Each layout's sample decoded and encoded again; prints how many were encoded and
  # halts with a failure naming every layout whose result references more or fewer
  # bytes than the layout's declared size. Each result is measured as it is made, since
  # a garbage collection may shrink a binary an append left larger.
  def own_size_expression(layouts)
    samples = layouts.map { |layout| "{'#{layout.name}', #{layout.size}, <<#{Samples.sample(layout).bytes.join(',')}>>}" }
    <<~ERLANG.tr("\n", ' ')
      Encoded = [{Layout, Size, binary:referenced_byte_size(erx_abi_layout:encode(Layout, Map))}
                 || {Layout, Size, Bytes} <- [#{samples.join(', ')}],
                    {ok, Map} <- [erx_abi_layout:decode(Layout, Bytes)]],
      Oversized = [Wrong || {_, Size, Referenced} = Wrong <- Encoded, Referenced =/= Size],
      io:format("~b encoded, oversized: ~p~n", [length(Encoded), Oversized]),
      halt(case Oversized of [] -> 0; _ -> 1 end).
    ERLANG
  end

  def layout_module(model) = Erx::ABI::LayoutEmitter.outputs(model).fetch(Erx::ABI::LayoutEmitter::ERLANG_PATH)

  # Compiles erx_abi_enums and erx_abi_layout of the model, with one text of the layout
  # module replaced when a fault is seeded, and evaluates the expression on them; a crash
  # in the expression halts with a failure status.
  def run_generated(model, expression, fault: nil)
    Dir.mktmpdir('erx-abi-layout-') do |work|
      text = layout_module(model)
      enums = Erx::ABI::ErlangEmitter.outputs(model).fetch(ENUMS_PATH)
      if fault
        assert_includes text + enums, fault.first
        text = text.sub(fault.first, fault.last)
        enums = enums.sub(fault.first, fault.last)
      end
      sources = { 'erx_abi_layout.erl' => text, 'erx_abi_enums.erl' => enums }.map do |name, body|
        File.join(work, name).tap { |path| File.write(path, body) }
      end
      # A seeded fault may leave a helper unused: -Werror holds only for the faultless text.
      flags = fault ? [] : ['-Werror']
      output, status = Open3.capture2e('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERLC'), *flags, '-o', work,
                                       *sources, stdin_data: '')
      assert status.success?, output
      guarded = "try begin #{expression.strip.delete_suffix('.')} end catch Class:Reason -> " \
                'io:format("~p~n", [{Class, Reason}]), halt(1) end.'
      Open3.capture2e('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-eval', guarded, stdin_data: '')
    end
  end
end
