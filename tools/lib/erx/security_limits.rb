# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'pathname'
require_relative 'doc_links'
require_relative 'error'
require_relative 'track'

module Erx
  # The security limits page, docs/guide/security-limits.md, answers for
  # every open security residual of the tracker (docs/design-tracker.md,
  # open_tagged with security_residual): each one is linked from the page,
  # under the section that explains it or in the group of "Not listed" that
  # says why the page leaves it out. And every tracker item the page links
  # is still open. The failure this prevents is a published list of security
  # limits that omits an open residual or keeps one that is closed.
  #
  # The page's links to docs/track/AREA/ID.dl are its record; the tracker's
  # side is the model Erx::Track.check returns, so nothing here reads a
  # facts file. The page's links are read with the document-link checker's
  # link grammar (Erx::DocLinks::LINK) and resolved from the page's
  # directory, so any spelling of a link to an item counts; a mention of
  # an item's file that is not such a link is refused, so no link the
  # check cannot read passes unseen. That each link names an existing
  # file is the document-link check's job, not this one's.
  module SecurityLimits
    PAGE = 'docs/guide/security-limits.md'
    TAG = :security_residual
    # A link target, resolved from the page's directory, that is a tracker item.
    ITEM = %r{\Adocs/track/[a-z0-9_-]+/(?<id>[a-z][a-z0-9_]*)\.dl\z}
    # Any mention of a tracker item's file, linked or not.
    MENTION = %r{track/[a-z0-9_-]+/[a-z][a-z0-9_]*\.dl}

    Link = Data.define(:id, :line)

    module_function

    # Checks the page under root against the tracker's model; true, or
    # Erx::Error with every problem, one line each.
    def check(model:, root:)
      residuals = model.rows(:open_tagged, tag: TAG).map { _1.item.to_s }
      open_ids = model.rows(:open).map { _1.item.to_s }
      problems = violations(residuals:, open_ids:, page_text: ::Track.read(root, PAGE))
      raise Error, "security limits page problems:\n#{problems.join("\n")}" unless problems.empty?

      true
    rescue ::Track::Error => e
      raise Error, e.message
    end

    # The page's links to tracker items, in page order, with their lines.
    def links(text)
      text.each_line.with_index(1).flat_map do |line, number|
        line.scan(DocLinks::LINK).filter_map do |(target)|
          resolved = Pathname.new(File.join(File.dirname(PAGE), target.split('#', 2).first)).cleanpath.to_s
          ITEM.match(resolved)&.then { Link.new(id: _1[:id], line: number) }
        end
      end
    end

    # The lines that mention an item's file more often than they link one.
    def unread_mentions(text, found)
      linked = found.map(&:line).tally
      text.each_line.with_index(1).filter_map do |line, number|
        number if line.scan(MENTION).size > linked.fetch(number, 0)
      end
    end

    # The problems, given the open residuals' ids, every open item's id and
    # the page's text: first each residual the page does not link, then each
    # link to an item that is not open, then each line that mentions an
    # item's file outside a link.
    def violations(residuals:, open_ids:, page_text:)
      found = links(page_text)
      linked = found.map(&:id)
      missing = (residuals - linked).sort.map do |id|
        "#{PAGE}: the open security residual #{id} is not on the page; link it under the section " \
          "that explains it, or in the group of \"Not listed\" that leaves it out (tools/track #{id})"
      end
      stale = found.reject { open_ids.include?(_1.id) }.map do |link|
        "#{PAGE}:#{link.line}: links tracker item #{link.id}, which is not open; remove the link, " \
          'and the limit\'s text if it was fixed, or reopen the item if the limit still holds'
      end
      unread = unread_mentions(page_text, found).map do |number|
        "#{PAGE}:#{number}: mentions a tracker item's file outside a link this check reads; " \
          'write it as one link, [text](../track/AREA/ID.dl), on one line'
      end
      missing + stale + unread
    end
  end
end
