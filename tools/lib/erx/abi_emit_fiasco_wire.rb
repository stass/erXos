# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi_emit_c'
require_relative 'abi_emit_calls'

module Erx
  module ABI
    # Emits the Fiasco root service's request binding from `wire fiasco_call`
    # (docs/design-abi.md, "The Fiasco request binding"; docs/design-fiasco.md,
    # "Admission"):
    #
    # * wire.h: each request's word count, which the decoder checks, and the
    #   longest; one opaque type for each object type a row's argument takes
    #   and one general type for an argument of several types or of any; the
    #   accessors a body reads an argument through (its rights, whether it is
    #   absent, and a general argument's object type); the dispatch; and each
    #   member's body prototype, which takes the caller, the request's view,
    #   one admitted argument for each capability field in the request's
    #   order, and the reply last. A view is the request without its
    #   capability fields, so a body reaches a capability only as an admitted
    #   argument and never reads the word a caller wrote for one.
    # * wire_impl.h: the complete argument types, for wire.c and object.c.
    # * wire_admitted.h: what an owner module reads of an argument, the
    #   record it names; object_impl.h, which no body file includes, and
    #   wire.c, which defines it, alone include it.
    # * wire.c: the accessors; each member's admission plan, in handles.h's
    #   types, and its entry, which refuses a caller its plan does not allow
    #   (ERX_ENOTSUP), admits the request's words by that plan when it has
    #   capability fields, and calls that member's body with the request's
    #   view; each request's view of its fields; and the dispatch from call
    #   number to entry.
    #
    # Every part of a member comes from one Row built from its wire row, and
    # a member's plan, entry and dispatch case are emitted together, so an
    # entry names the plan and the body of its own member and of no other.
    module FiascoWireEmitter
      WIRE = 'fiasco_call'
      DIRECTORY = 'liberx/backend/fiasco/generated'
      # The type of an argument of several object types or of any.
      GENERAL = 'object'
      WORD_BYTES = 8

      module_function

      def outputs(schema)
        wire = schema.wires[WIRE]
        return {} unless wire

        rows = wire.members.map { |member| Row.new(schema: schema, wire: wire, member: member) }
        { "#{DIRECTORY}/wire.h" => header(rows), "#{DIRECTORY}/wire_impl.h" => impl_header(rows),
          "#{DIRECTORY}/wire_admitted.h" => admitted_header(rows),
          "#{DIRECTORY}/wire.c" => source(rows) }
      end

      def argument_type(object) = "erx_fiasco_arg_#{object}_t"

      # Every request layout the rows take, and every layout nested in one,
      # inner first, so each view is defined before a view that holds it.
      def view_layouts(rows)
        rows.map(&:request).flat_map { |layout| nested_layouts(layout) }.uniq(&:name)
      end

      def nested_layouts(layout)
        inner = layout.fields.select { |field| nested?(field) }.flat_map { |field| nested_layouts(field.type) }
        [*inner, layout]
      end

      def capability?(field) = field.type.name == 'cap'
      def nested?(field) = field.type.is_a?(Layout) && !capability?(field)

      # A request layout's view: erx_fiasco_X_view for erx_fiasco_X_request.
      def view_tag(layout) = "#{CEmitter.name(layout.name).delete_suffix('_request')}_view"
      def view_type(layout) = "#{view_tag(layout)}_t"
      def view_function(layout) = "wire_#{view_tag(layout).delete_prefix('erx_fiasco_')}"

      # The fields a view keeps, by name: all but the capability fields, a
      # nested layout through its own view. An array would need a copy of its
      # own, and no request has one, so a request with an array is refused.
      def view_fields(layout)
        layout.fields.reject { |field| capability?(field) }.to_h do |field|
          if field.array?
            raise Error, "wire #{WIRE}: #{layout.name}.#{field.name} is an array, which a request's view does not copy"
          end

          [field, nested?(field) ? view_type(field.type) : CEmitter.c_type(field.type)]
        end
      end

      def view_definition(layout)
        ["typedef struct #{view_tag(layout)} #{view_type(layout)};", "struct #{view_tag(layout)} {",
         *view_fields(layout).map { |field, type| "\t#{type}\t#{field.name};" }, '};', '']
      end

      # A request's view, field by field.
      def view_converter(layout)
        fields = view_fields(layout).keys.map do |field|
          value = nested?(field) ? "#{view_function(field.type)}(&request->#{field.name})" : "request->#{field.name}"
          "\t\t.#{field.name} = #{value},"
        end
        ["static #{view_type(layout)}", "#{view_function(layout)}(const #{CEmitter.c_type(layout)} *request)", '{',
         "\tconst #{view_type(layout)} view = {", *fields, "\t};", '', "\treturn (view);", '}', '']
      end

      # The object types the rows' arguments take, general last.
      def argument_objects(rows)
        objects = rows.flat_map { |row| row.arguments.map(&:object) }.uniq
        (objects - [GENERAL]).sort + (objects & [GENERAL])
      end

      def header(rows)
        guard = 'ERX_FIASCO_GENERATED_WIRE_H'
        [CEmitter::NOTICE.chomp, "#ifndef #{guard}", "#define #{guard}", '',
         '#include <stdint.h>', '', '#include "erx/abi.h"', '#include "liberx/backend/fiasco/object.h"', '',
         '/* The longest request, in words: the decoder holds this many. */',
         "#define ERX_FIASCO_WIRE_WORDS_MAX\tUINT32_C(#{rows.map(&:words).max})", '',
         '/* How many words a request of this number has, or 0 when it has none. */',
         'static inline uint32_t', 'erx_fiasco_wire_words(int64_t number)', '{', "\tswitch (number) {",
         *rows.flat_map(&:words_case), "\tdefault:", "\t\treturn (0);", "\t}", '}', '',
         '/*',
         ' * An admitted argument of one object type, and of several or any (object): opaque',
         ' * outside object.c and wire.c, which alone include wire_impl.h.',
         ' */',
         *argument_objects(rows).map { |object| "typedef struct erx_fiasco_arg_#{object}\t#{argument_type(object)};" }, '',
         *accessor_declarations(argument_objects(rows)),
         '/*',
         ' * What a body reads of a request: its fields but its capability fields, which reach',
         ' * the body only as admitted arguments (docs/design-fiasco.md, "What a body can reach").',
         ' */',
         *view_layouts(rows).flat_map { |layout| view_definition(layout) },
         '/*',
         ' * Runs a request the decoder accepted: admits its capability fields by its',
         " * member's plan, then calls that member's body, whose status it returns. words are",
         ' * the request, caller first.',
         ' */',
         "int\terx_fiasco_wire_dispatch(const erx_fiasco_caller_t *caller, uint32_t call,",
         "\t    const uint64_t *words, erx_fiasco_reply_t *reply);", '',
         "/* Each member's body: caller, request, admitted arguments in the request's order, reply. */",
         *rows.map(&:prototype), '', "#endif /* #{guard} */", ''].join("\n")
      end

      # What a body reads of an argument of each type, and the generic name
      # it calls them by: the rights of the entry that admitted it (or of its
      # reserved value), whether it is absent (ERX_CAP_NULL where its row
      # admits that), and a general argument's object type.
      ACCESSORS = { 'rights' => 'uint32_t', 'absent' => 'bool' }.freeze

      def accessor_declarations(objects)
        functions = objects.flat_map do |object|
          ACCESSORS.map { |name, type| "#{type}\terx_fiasco_arg_#{object}_#{name}(const #{argument_type(object)} *argument);" }
        end
        generic = ACCESSORS.keys.flat_map do |name|
          ["#define erx_fiasco_arg_#{name}(argument) _Generic((argument), \\",
           *objects.map { |object| "\tconst #{argument_type(object)} *: erx_fiasco_arg_#{object}_#{name}#{object == objects.last ? ')(argument)' : ', \\'}" }]
        end
        ['/*',
         ' * What a body reads of an admitted argument: erx_fiasco_arg_rights, the rights of the',
         ' * entry that admitted it or those its reserved value carries; erx_fiasco_arg_absent,',
         ' * whether it is ERX_CAP_NULL where its row admits that; and a general argument\'s',
         ' * object type, or 0 when it is absent.',
         ' */',
         *functions, "erx_ktype_t\terx_fiasco_arg_#{GENERAL}_type(const #{argument_type(GENERAL)} *argument);",
         *generic, '']
      end

      def accessor_definitions(objects)
        objects.flat_map do |object|
          ACCESSORS.flat_map do |name, type|
            [type, "erx_fiasco_arg_#{object}_#{name}(const #{argument_type(object)} *argument)", '{',
             "\treturn (erx_fiasco_admitted_#{name}(&argument->admitted));", '}', '']
          end
        end + ['erx_ktype_t', "erx_fiasco_arg_#{GENERAL}_type(const #{argument_type(GENERAL)} *argument)", '{',
               "\treturn (erx_fiasco_admitted_type(&argument->admitted));", '}', '']
      end

      # What an owner reads of an argument of each type: the record it names,
      # as the record's index, or NULL where it names none (absent, the root's
      # own space or budget, the calling thread or an own thread), so no owner
      # can take index 0 of an argument that names no record for record 0.
      def admitted_header(rows)
        guard = 'ERX_FIASCO_GENERATED_WIRE_ADMITTED_H'
        [CEmitter::NOTICE.chomp, "#ifndef #{guard}", "#define #{guard}", '',
         '#include <stdint.h>', '', '#include "liberx/backend/fiasco/generated/wire.h"', '',
         '/*',
         ' * The record an admitted argument names, for the modules that own records',
         ' * (docs/design-fiasco.md, "What a body can reach"): its index, or NULL where the',
         ' * argument names no record of an entry: absent, or a reserved value (any caller\'s',
         ' * ERX_CAP_SELF, the calling thread or an own thread), which reaches its record, if',
         ' * any, through no entry, so no owner takes the caller\'s own object for a record.',
         ' * Only object_impl.h and wire.c include this.',
         ' */',
         *argument_objects(rows).map { |object| "const uint32_t\t*#{record_name(object)}(const #{argument_type(object)} *argument);" },
         '', "#endif /* #{guard} */", ''].join("\n")
      end

      def record_name(object) = "erx_fiasco_arg_#{object}_record"

      def record_definitions(objects)
        objects.flat_map do |object|
          ['const uint32_t *', "#{record_name(object)}(const #{argument_type(object)} *argument)", '{',
           "\treturn (argument->admitted.named == ERX_BACKEND_NAMED_RECORD && argument->admitted.entry != 0 ?",
           "\t    &argument->admitted.index : NULL);",
           '}', '']
        end
      end

      def impl_header(rows)
        guard = 'ERX_FIASCO_GENERATED_WIRE_IMPL_H'
        structs = argument_objects(rows).flat_map do |object|
          ["struct erx_fiasco_arg_#{object} {", "\terx_backend_admitted_t\tadmitted;", '};', '']
        end
        [CEmitter::NOTICE.chomp, "#ifndef #{guard}", "#define #{guard}", '',
         '#include "liberx/backend/core/handles.h"', '#include "liberx/backend/fiasco/generated/wire.h"', '',
         '/*',
         " * The admitted arguments' types, each one admitted argument in a struct of its own,",
         ' * so one type does not convert to another. Only object.c and wire.c include this.',
         ' */',
         *structs, "#endif /* #{guard} */", ''].join("\n")
      end

      def source(rows)
        definitions, cases = rows.map { |row| [row.definitions, row.dispatch_case] }.transpose
        [CEmitter::NOTICE.chomp, '#include <stddef.h>', '#include <stdint.h>', '',
         '#include "erx/abi.h"', '#include "liberx/backend/core/handles.h"',
         '#include "liberx/backend/fiasco/object.h"', '#include "liberx/backend/fiasco/generated/wire_admitted.h"',
         '#include "liberx/backend/fiasco/generated/wire_impl.h"', '',
         *accessor_definitions(argument_objects(rows)),
         *record_definitions(argument_objects(rows)),
         *view_layouts(rows).flat_map { |layout| view_converter(layout) },
         *definitions.flatten,
         'int',
         'erx_fiasco_wire_dispatch(const erx_fiasco_caller_t *caller, uint32_t call, const uint64_t *words,',
         '    erx_fiasco_reply_t *reply)', '{', "\tswitch (call) {", *cases.flatten,
         "\tdefault:", "\t\treturn (ERX_EINVAL);", "\t}", '}', ''].join("\n")
      end

      # One capability field of a member's request: its C name, the word it
      # lies in, the argument type it takes and its plan alternatives.
      Argument = Data.define(:name, :word, :object, :capability)

      # One member of the wire, and every part of it the emitter writes.
      class Row
        attr_reader :arguments

        def request = @member.request

        def initialize(schema:, wire:, member:)
          unless (member.request.size % WORD_BYTES).zero?
            raise Error, "wire #{wire.name}: #{member.name}'s request #{member.request.name} is " \
                         "#{member.request.size} bytes, not whole words, so the decoder's word count would drop its tail"
          end

          @schema = schema
          @member = member
          @name = member.name
          @constant = if schema.types.fetch(wire.name).members.key?(member.name)
                        CEmitter.constant("#{wire.name}_#{member.name}")
                      else
                        CEmitter.constant("call_#{member.name}")
                      end
          @arguments = member.arguments.map { |argument| argument_of(argument) }.freeze
        end

        def words = @member.request.size / WORD_BYTES

        def words_case = ["\tcase #{@constant}:\t/* #{@member.request.name} */", "\t\treturn (#{words});"]

        def prototype
          parameters = ['const erx_fiasco_caller_t *caller', "const #{FiascoWireEmitter.view_type(request)} *request",
                        *@arguments.map { |argument| "const #{FiascoWireEmitter.argument_type(argument.object)} *#{argument.name}" },
                        'erx_fiasco_reply_t *reply']
          wrapped("int\t#{body}(", parameters, ');')
        end

        def definitions = [*plan, *entry]

        def dispatch_case = ["\tcase #{@constant}:", "\t\treturn (#{entry_name}(caller, words, reply));"]

        private

        def body = "erx_fiasco_body_#{@name}"
        def entry_name = "wire_#{@name}"
        def plan_name = "wire_#{@name}_plan"
        def fields_name = "wire_#{@name}_fields"
        def request_type = CEmitter.c_type(@member.request)

        def argument_of(argument)
          alternatives = argument.capability.alternatives
          object = alternatives.size == 1 && alternatives.first.object != Model::CAPABILITY_ANY ? alternatives.first.object : GENERAL
          Argument.new(name: argument.field.tr('.', '_'), word: argument.offset / WORD_BYTES, object: object,
                       capability: argument.capability)
        end

        def alternatives_name(argument) = "wire_#{@name}_#{argument.name}"

        def alternative(choice)
          type = choice.object == Model::CAPABILITY_ANY ? 'ERX_BACKEND_TYPE_ANY' : CEmitter.constant("k_#{choice.object}")
          "\t{ .type = #{type}, .rights = #{CallEmitter.rights_expression(@schema, choice.rights)} },"
        end

        def field(argument)
          "\t{ .word = #{argument.word}, .null = #{argument.capability.null}, " \
            ".count = #{argument.capability.alternatives.size}, .alternatives = #{alternatives_name(argument)} },"
        end

        def plan
          alternatives = @arguments.flat_map do |argument|
            ["static const erx_backend_admit_alternative_t #{alternatives_name(argument)}[] = {",
             *argument.capability.alternatives.map { |choice| alternative(choice) }, '};']
          end
          fields, table = if @arguments.empty?
                            ['NULL', []]
                          else
                            [fields_name, ["static const erx_backend_admit_field_t #{fields_name}[] = {",
                                           *@arguments.map { |argument| field(argument) }, '};']]
                          end
          ["/* #{@name}: caller #{@member.caller} */", *alternatives, *table,
           "static const erx_backend_admit_plan_t #{plan_name} = {",
           "\t.caller = #{CEmitter.constant("backend_caller_#{@member.caller}")}, .count = #{@arguments.size}, .fields = #{fields}",
           '};', '']
        end

        # Refuses a caller this member's plan does not allow, before anything
        # reads the request's capability fields, so a task's call of a root
        # member is ERX_ENOTSUP whatever its handles name; then admits the
        # request's words by the plan, when it has capability fields, copies
        # them into its request and calls its body with the request's view.
        # The copy, not a cast of the words, is how they become the request's
        # typed fields (some are not words) without reading one type through
        # another; the root is freestanding, hence __builtin_memcpy.
        def entry
          locals = if @arguments.empty?
                     ["\t#{request_type} request;", "\t#{FiascoWireEmitter.view_type(request)} view;"]
                   else
                     ["\terx_backend_admitted_t admitted[#{@arguments.size}];", "\t#{request_type} request;",
                      "\t#{FiascoWireEmitter.view_type(request)} view;", "\tint status;"]
                   end
          admit = if @arguments.empty?
                    []
                  else
                    [wrapped("\tstatus = erx_fiasco_object_admit(", ['caller', "&#{plan_name}", 'words', 'admitted'], ');'),
                     "\tif (status != ERX_OK)", "\t\treturn (status);"]
                  end
          check = ["\tif (#{plan_name}.caller == ERX_BACKEND_CALLER_ROOT && !erx_fiasco_caller_root(caller))",
                   "\t\treturn (ERX_ENOTSUP);"]
          handed = @arguments.each_with_index.map do |argument, index|
            "&(const #{FiascoWireEmitter.argument_type(argument.object)}){ .admitted = admitted[#{index}] }"
          end
          ['static int',
           wrapped("#{entry_name}(", ['const erx_fiasco_caller_t *caller', 'const uint64_t *words', 'erx_fiasco_reply_t *reply'],
                   ')').gsub(/^\t    /, '    '),
           '{', *locals, '', *check, *admit,
           "\t__builtin_memcpy(&request, words, sizeof(request));",
           "\tview = #{FiascoWireEmitter.view_function(request)}(&request);",
           wrapped("\treturn (#{body}(", ['caller', '&view', *handed, 'reply'], '));'), '}', '']
        end

        # A call or prototype filled to 100 columns, a tab counting eight, its
        # continuation lines indented by a tab and four spaces.
        def wrapped(head, arguments, tail)
          lines = [head]
          arguments.each_with_index do |argument, index|
            text = index == arguments.size - 1 ? "#{argument}#{tail}" : "#{argument},"
            joined = lines.last.end_with?('(') ? "#{lines.last}#{text}" : "#{lines.last} #{text}"
            if joined.gsub("\t", ' ' * 8).length <= 100
              lines[-1] = joined
            else
              lines << "\t    #{text}"
            end
          end
          lines.join("\n")
        end
      end
    end
  end
end
