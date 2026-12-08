# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # Times in the store: integers YYYYMMDDHHMM in UTC, the interval track.dl
  # gives every time column.
  module Times
    LOW = 200_001_010_000
    HIGH = 299_912_312_359
    DATE = /\A(\d{4})-(\d{2})-(\d{2})\z/
    MINUTE = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})\z/

    module_function

    # Whether a declared column holds a time: its type ends in the time
    # interval, through any domain.
    def column?(column) = (column.root in Strata::Interval[low: LOW, high: HIGH])

    def of(time) = time.getutc.strftime("%Y%m%d%H%M").to_i

    def to_time(value) = Time.utc(*value.to_s.unpack("a4a2a2a2a2").map(&:to_i))

    def before(value, hours:) = of(to_time(value) - (hours * 3600))

    def show(value) = to_time(value).strftime("%Y-%m-%dT%H:%M")

    # A time written YYYY-MM-DD (23:59 of that day) or YYYY-MM-DDTHH:MM,
    # both UTC. A date that does not exist is refused, not rolled over.
    def parse(text)
      parts = MINUTE.match(text)&.captures || DATE.match(text)&.captures&.push("23", "59")
      raise UsageError, "time #{text}: write YYYY-MM-DD or YYYY-MM-DDTHH:MM, in UTC" unless parts

      value = parts.join.to_i
      exists = begin
        of(Time.utc(*parts.map(&:to_i))) == value
      rescue ArgumentError
        false
      end
      raise UsageError, "time #{text}: no such time" unless exists && value.between?(LOW, HIGH)

      value
    end
  end
end
