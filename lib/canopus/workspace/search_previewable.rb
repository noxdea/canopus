# frozen_string_literal: true

module Canopus
  class Workspace
    # Shows the matches of the find prompt while the query is typed.
    module SearchPreviewable
      PREVIEW_KINDS = %i[search replace_query replace_value].freeze
      PREVIEW_LIMIT = 1024 * 1024
      SEED_LIMIT = 200
      private_constant :PREVIEW_KINDS, :PREVIEW_LIMIT, :SEED_LIMIT

      def search_match_decorations(buffer, rows, _current = nil)
        matched, version, ranges = @search_preview
        return [] unless matched.equal?(buffer) && version == buffer.version

        rope = buffer.rope
        first = rope.line_start([rows.begin, buffer.line_count - 1].min)
        last = rows.end < buffer.line_count ? rope.line_start(rows.end) : rope.bytesize
        index = ranges.bsearch_index { |range| range.end > first } || ranges.length
        items = []
        while (range = ranges[index]) && range.begin < last
          items << Decoration::Item.new(:highlight, range, nil, nil, {color: :"search.match"}.freeze, 5, :search_match, nil)
          index += 1
        end
        items
      end

      # Keep the selected word as the query until something is typed over it.
      def seed_search_query
        range = @palette[:selection]
        return if range.nil? || range.size > SEED_LIMIT

        text = editor.buffer.rope.byteslice(range).to_s
        return if text.include?("\n")

        @palette[:query], @palette[:seeded] = +text, true
      end

      def preview_search
        return unless PREVIEW_KINDS.include?(@palette[:kind])

        clear_search_preview
        @palette.delete(:status)
        buffer, query = editor.buffer, @palette[:pattern] || @palette[:query]
        return if query.empty? || buffer.rope.bytesize > PREVIEW_LIMIT

        pattern, options = search_query(query, @palette)
        ranges = editor.search(pattern, **options)
        @palette[:status] = ranges.length == 1 ? "1 match" : "#{ranges.length} matches"
        @search_preview = [buffer, buffer.version, ranges.reject { |range| range.size.zero? }]
        @decorations.invalidate(:search_match)
      rescue Error, RegexpError => error
        @palette[:status] = error.message
      end

      def clear_search_preview
        return unless @search_preview

        @search_preview = nil
        @decorations.invalidate(:search_match)
      end
    end
  end
end
