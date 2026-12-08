# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # The program of track.dl and the one route from store text to a
  # checked model. A Strata error or finding becomes a Refusal whose lines
  # name the store file, the program or "edit" as the place at fault.
  module Rules
    FILE = File.expand_path("../../track.dl", __dir__)
    PROGRAM = Strata.program(files: [FILE])
    # The relations only a write states: the editable ones (LANGUAGE.md
    # R57) that no world reader states.
    STORE = (PROGRAM.relations.keys - PROGRAM.fixed_relations.keys - World::RELATIONS).freeze

    module_function

    # The database of the store's text; name is the file it came from.
    def database(text, name:)
      database = PROGRAM.database(text:)
      stated = database.stated.find { World::RELATIONS.include?(_1.relation) }
      raise Refusal, "#{name}:#{stated.at.line}: #{stated.relation} is read from the world, never stored" if stated

      database
    rescue Strata::Error => e
      raise Refusal, e.message.sub(/\A\(text\):/) { "#{name}:" }
    end

    # The checked model, or a Refusal listing every finding.
    def model(database, name:)
      database.check!
    rescue Strata::Rejected => e
      raise Refusal, e.findings.map { finding_line(_1, name) }.join("\n")
    rescue Strata::LimitError => e
      raise Refusal, e.message
    end

    # The store relations' rows as the store's text, sorted (R61).
    def dump(model) = Strata.dump(STORE.flat_map { model.rows(_1).to_a })

    def finding_line(finding, name)
      place = case finding.location.file
              when "(text)" then "#{name}:#{finding.location.line}"
              when FILE then "track.dl:#{finding.location.line}"
              else "edit"
              end
      "#{place}: #{finding.to_s.delete_prefix("#{finding.location}: ")}"
    end
    private_class_method :finding_line
  end
end
