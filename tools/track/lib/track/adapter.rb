# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "digest"

module Track
  # A project's adapter: a Ruby file defining a module TrackAdapter with up
  # to three methods, trunk, criteria(show) and verdict(gate); a missing
  # one takes the core's default. The file is loaded into a namespace of
  # its own. Whatever the adapter raises or returns out of shape is a
  # Refusal naming it, and every string it returns is checked to be one
  # Strata can hold. Criterion ids are unique.
  class Adapter
    DEFAULT_TRUNK = "main"
    STATES = %i[passed failed running missing].freeze
    STRING_BYTES = 65_536
    NOTE_CHARS = 200

    # A Refusal that is the adapter's own, with its reason alone.
    class Failure < Refusal
      attr_reader :reason

      def initialize(path, reason)
        @reason = reason
        super("adapter #{path}: #{reason}")
      end
    end

    # The adapter of the file at path, or the core's defaults without one.
    def initialize(path = nil)
      @path = path || "(none)"
      @adapter = path && guard { load_module(path) }
      freeze
    end

    # The digest a criterion's text is joined on: the first 16 hexadecimal
    # digits of the SHA-256 of the text with every run of whitespace made
    # one space and none at either end, so rewrapping changes nothing.
    def self.digest(text) = Digest::SHA256.hexdigest(text.split.join(" "))[0, 16]

    attr_reader :path

    def trunk
      name = string(call(:trunk) { DEFAULT_TRUNK }, "trunk")
      refuse("trunk #{name.inspect} is not a branch name") unless name.match?(%r{\A[A-Za-z0-9_][A-Za-z0-9_./-]*\z})
      name
    end

    # The criteria, each with the digest of its text. show.call(path) gives
    # a file's text on the trunk.
    def criteria(show)
      raised = []
      relay = lambda do |file|
        show.call(file)
      rescue Track::Error => e
        raised << e
        raise
      end
      rows = call(:criteria, relay, passing: raised) { [] }
      refuse("criteria returned #{rows.class}, not an Array") unless rows.is_a?(Array)
      criteria = rows.map do |row|
        refuse("a criterion is not [id, milestone, location, text]") unless row.is_a?(Array) && row.size == 4
        id, milestone, at, text = row
        refuse("the text of criterion #{id.inspect} is not a String") unless text.is_a?(String)
        World::Criterion.new(id: string(id, "id"), milestone: string(milestone, "milestone"), at: string(at, "location"),
                             text: Adapter.digest(text.dup.force_encoding(Encoding::UTF_8).scrub))
      end
      twice = criteria.map(&:id).tally.select { _2 > 1 }.keys
      refuse("criterion #{twice.join(', ')} is given more than once") unless twice.empty?
      criteria
    end

    # [state, commit, note]: the gate's verdict, or :unknown with the
    # adapter's reason as the note when it gave none. A failure to give
    # one is the gate's alone; it never refuses the run.
    def verdict(gate)
      return [:unknown, "", ""] unless @adapter.respond_to?(:verdict)

      guard do
        case (result = @adapter.verdict(gate))
        in [Symbol => state, String => commit] if STATES.include?(state)
          [state, string(commit, "commit"), ""]
        else
          refuse("verdict(#{gate.inspect}) returned #{result.inspect[0, 80]}, not [STATE, COMMIT]")
        end
      end
    rescue Failure => e
      [:unknown, "", e.reason.slice(0, NOTE_CHARS)]
    end

    private

    def load_module(path)
      namespace = Module.new
      Kernel.load(path, namespace)
      found = namespace.const_defined?(:TrackAdapter, false) && namespace.const_get(:TrackAdapter, false)
      refuse("defines no module TrackAdapter") unless found.is_a?(Module)
      found
    end

    def call(name, *args, passing: [])
      return yield unless @adapter.respond_to?(name)

      guard(passing) { @adapter.public_send(name, *args) }
    end

    # The adapter's own failures become a Refusal naming it: what it
    # raises, an exit it calls and a stack it overflows. Only two errors
    # pass through as they are: a Refusal already naming the adapter, and
    # an error in passing, the very one the core's show callback raised
    # (a git command that failed), so a Track::Error the adapter raises
    # itself is always its own failure.
    def guard(passing = [])
      yield
    rescue Failure
      raise
    rescue Track::Error => e
      raise if passing.any? { e.equal?(_1) }

      refuse(first_line(e))
    rescue SystemExit => e
      refuse("called exit with status #{e.status}")
    rescue StandardError, ScriptError, SystemStackError => e
      refuse(first_line(e))
    end

    # What the adapter said, as one line of valid UTF-8; it never fails,
    # whatever the exception's message is.
    def first_line(error)
      text = begin
        error.message.to_s
      rescue StandardError, SystemStackError
        error.class.name.to_s
      end
      text.dup.force_encoding(Encoding::UTF_8).scrub.lines.first.to_s.chomp
    end

    def string(value, what)
      refuse("#{what} is a #{value.class}, not a String") unless value.is_a?(String)
      text = value.dup.force_encoding(Encoding::UTF_8)
      refuse("#{what} is not valid UTF-8") unless text.valid_encoding?
      refuse("#{what} holds a control character") if text.match?(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/)
      refuse("#{what} is longer than #{STRING_BYTES} bytes") if text.bytesize > STRING_BYTES
      text
    end

    def refuse(message) = raise(Failure.new(path, message))
  end
end
