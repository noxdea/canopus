# frozen_string_literal: true

module Canopus
  module Vim::TextObjectSelectable
    private

    def text_object(key, inner:, count: 1)
      position, ending = character_offset(cursor_position), @editor.buffer.rope.bytesize
      case key
      when "w", "W"
        return if ending.zero?
        big = key == "W"
        class_at = ->(offset) { word_class(character(offset), big) }
        first = last = [position, previous_offset(ending)].min
        initial = class_at.(first)
        first = previous_offset(first) while first.positive? && class_at.(previous_offset(first)) == initial && !character(previous_offset(first)).include?("\n")
        last = next_offset(last) while last < ending && class_at.(last) == initial && !character(last).include?("\n")
        (count - 1).times do
          last = next_offset(last) while !inner && last < ending && class_at.(last) == :space
          klass = class_at.(last)
          last = next_offset(last) while last < ending && class_at.(last) == klass
        end
        unless inner
          if initial == :space
            klass = class_at.(last)
            last = next_offset(last) while last < ending && class_at.(last) == klass
          else
            trailing = last
            last = next_offset(last) while last < ending && character(last).match?(/[ \t]/)
            first = previous_offset(first) while last == trailing && first.positive? && character(previous_offset(first)).match?(/[ \t]/)
          end
        end
        first...last
      when "p" then paragraph_object(inner, count)
      when "s" then sentence_object(inner, count)
      when "t" then tag_object(position, inner, count)
      when '"', "'", "`"
        start, _ending, characters, offsets = character_line(position)
        position = offsets.bsearch_index { |value| value >= position - start }
        ending = offsets.bsearch_index { |value| value >= line_end(row_at(start)) - start }
        quotes = (0...ending).select { |index| characters[index] == key && !escaped_character?(characters, index) }
        pairs = quotes.each_slice(2).select { |pair| pair.length == 2 }
        pair = pairs.find { |first, last| first <= position && position <= last } || pairs.find { |first, _| first > position }
        return unless pair
        first, last = pair
        if inner
          first += 1
        else
          trailing = last + 1
          last += 1 while last + 1 < ending && characters[last + 1].match?(/[ \t]/)
          first -= 1 while last + 1 == trailing && first.positive? && characters[first - 1].match?(/[ \t]/)
        end
        (start + offsets[first])...(start + offsets[inner ? pair.last : last + 1])
      else
        left, right = {"(" => ["(", ")"], ")" => ["(", ")"], "b" => ["(", ")"],
          "[" => ["[", "]"], "]" => ["[", "]"], "{" => ["{", "}"], "}" => ["{", "}"],
          "B" => ["{", "}"], "<" => ["<", ">"], ">" => ["<", ">"]}[key]
        return unless left
        stack, enclosing = [], []
        offset, pattern = -1, Regexp.union(left, right)
        while enclosing.length < count && (offset = source.byteindex(pattern, offset + 1))
          next unless whole_character?(offset)
          if source.getbyte(offset) == left.ord
            stack << offset
          elsif !stack.empty?
            first = stack.pop
            enclosing << [first, offset] if first <= position && offset >= position
          end
        end
        first, last = enclosing[count - 1]
        return unless first
        first += 1 if inner
        last += 1 unless inner
        first...last
      end
    end

    def escaped_character?(characters, index)
      slashes = 0
      while index.positive? && characters[index - 1] == "\\"
        slashes += 1
        index -= 1
      end
      slashes.odd?
    end

    def paragraph_object(inner, count)
      first = last = row_at(cursor_position)
      blank = @editor.buffer.line(first).strip.empty?
      first -= 1 while first.positive? && @editor.buffer.line(first - 1).strip.empty? == blank
      last += 1 while last < last_row && @editor.buffer.line(last + 1).strip.empty? == blank
      (count - 1).times do
        last += 1 while last < last_row && @editor.buffer.line(last + 1).strip.empty?
        last += 1 while last < last_row && !@editor.buffer.line(last + 1).strip.empty?
      end
      unless inner
        ending = last
        last += 1 while last < last_row && @editor.buffer.line(last + 1).strip.empty? != blank
        first -= 1 while last == ending && first.positive? && @editor.buffer.line(first - 1).strip.empty?
      end
      line_start(first)...(last + 1 < @editor.buffer.line_count ? line_start(last + 1) : @editor.buffer.rope.bytesize)
    end

    def sentence_object(inner, count)
      positions, first = [], 0
      source.to_enum(:scan, /[.!?]["')\]]*(?=\s|\z)|\n[ \t]*\n/).each do
        ending = Regexp.last_match.byteoffset(0).last
        positions << (first...ending)
        first = ending
      end
      positions << (first...source.bytesize) if first < source.bytesize
      index = positions.index { |range| range.end > cursor_position }
      return unless index
      first = positions[index].begin
      last = positions[[index + count - 1, positions.length - 1].min].end
      first += source.byteslice(first...last)[/\A\s*/].bytesize
      if inner
        last -= source.byteslice(first...last)[/\s*\z/].bytesize
      else
        last += source.byteslice(last..)[/\A\s*/].bytesize
      end
      first...last
    end

    def tag_object(position, inner, count)
      stack, enclosing = [], []
      source.to_enum(:scan, /<\/?([\w:-]+)\b(?:"[^"]*"|'[^']*'|[^'">])*>/).each do
        match = Regexp.last_match
        first, last = match.byteoffset(0)
        if match[0].start_with?("</")
          opening = stack.rindex { |item| item[0] == match[1] }
          next unless opening
          _tag, left, content = stack[opening]
          stack.slice!(opening..)
          enclosing << [left, content, first, last] if left <= position && last > position
        elsif !match[0].end_with?("/>")
          stack << [match[1], first, last]
        end
      end
      entry = enclosing[count - 1]
      entry && (inner ? entry[1]...entry[2] : entry[0]...entry[3])
    end
  end
end
