# frozen_string_literal: true

module Canopus
  module Vim::Motionable
    private
    def source
      if @source_version != @editor.buffer.version
        @source_version = @editor.buffer.version
        @source = @editor.buffer.text
      end
      @source
    end

    # Characters are addressed by byte offset and split one line at a time, since
    # a grapheme never crosses a line break. Splitting the whole document after
    # every edit made each command cost as much as reading the file again.
    def character_line(offset)
      rope = @editor.buffer.rope
      return @character_line if @character_line && @character_rope.equal?(rope) && offset >= @character_line[0] && offset < @character_line[1]
      row = row_at(offset)
      row -= 1 if rope.line_start(row) > offset # Between CR and LF.
      first = rope.line_start(row)
      ending = row + 1 < rope.line_count ? rope.line_start(row + 1) : rope.bytesize + 1
      total = 0
      characters = rope.byteslice(first...[ending, rope.bytesize].min).to_s.grapheme_clusters
      offsets = [0] + characters.map { |character| total += character.bytesize }
      @character_rope = rope
      @character_line = [first, ending, characters, offsets].freeze
    end
    def character(offset)
      first, _ending, characters, offsets = character_line(offset)
      index = offsets.bsearch_index { |value| value >= offset - first }
      characters[index] || (character(first + offsets.last) if offset < first + offsets.last)
    end
    def character_at(offset) = character(offset) || ""
    # Round up to the start of a character.
    def character_offset(offset)
      first, _ending, _characters, offsets = character_line(offset)
      first + (offsets.bsearch { |value| value >= offset - first } || offsets.last)
    end
    def row_at(offset) = @editor.buffer.rope.point_at(offset.clamp(0, @editor.buffer.rope.bytesize)).row
    def line_start(row) = @editor.buffer.rope.line_start(row.clamp(0, @editor.buffer.line_count - 1))
    def line_end(row) = line_start(row) + @editor.buffer.line(row).bytesize
    def last_row
      count = @editor.buffer.line_count
      count > 1 && @editor.buffer.line(count - 1).empty? ? count - 2 : count - 1
    end
    def next_offset(offset)
      offset = character_offset(offset)
      first, _ending, _characters, offsets = character_line(offset)
      following = offsets.bsearch { |value| value > offset - first }
      following ? first + following : offset
    end
    def previous_offset(offset)
      offset = character_offset(offset)
      return 0 unless offset.positive?
      first, _ending, _characters, offsets = character_line(offset - 1)
      first + offsets[offsets.bsearch_index { |value| value >= offset - first } - 1]
    end
    def normal_offset(offset)
      row = [row_at(offset), last_row].min
      first, ending = line_start(row), line_end(row)
      return first if first == ending
      offset.clamp(first, previous_offset(ending))
    end
    def first_nonblank(row)
      line_start(row) + @editor.buffer.line(row)[/\A[ \t]*/].bytesize
    end
    def horizontal(offset, amount, insertion: false)
      row = row_at(offset)
      first, ending = line_start(row), line_end(row)
      offsets = character_line(offset)[3]
      index = offsets.bsearch_index { |value| value >= offset - first }
      target = first + offsets[(index + amount).clamp(0, offsets.length - 1)]
      ending = previous_offset(ending) if !insertion && ending > first
      target.clamp(first, ending)
    end

    def column_at(offset)
      column = 0
      @editor.buffer.rope.byteslice(line_start(row_at(offset))...offset).to_s.each_grapheme_cluster do |character|
        column += cell_width(character, column)
      end
      column
    end
    def offset_at(row, column, insertion: false)
      offset, current = line_start(row), 0
      @editor.buffer.line(row).each_grapheme_cluster do |character|
        break if current >= column
        width = cell_width(character, current)
        break if current + width > column
        current += width
        offset += character.bytesize
      end
      insertion ? offset : normal_offset(offset)
    end

    def move_to(offset)
      if visual?
        @visual_head = normal_offset(offset)
        update_visual
      else
        @editor.select(normal_offset(offset))
      end
      @editor.reveal_cursor
    end

    def move(key, count, explicit: false)
      if (motion = motion_target(key, count, explicit: explicit))
        move_to(motion.first)
      end
    end

    def motion_target(key, count, explicit: false)
      offset, row = cursor_position, row_at(cursor_position)
      inclusive, linewise = false, false
      vertical = %w[j k up down ctrl-f ctrl-b ctrl-d ctrl-u].include?(key)
      @goal_column = nil unless vertical
      target = case key
      when "h", "left", "l", "right"
        amount = %w[h left].include?(key) ? -count : count
        horizontal(offset, amount, insertion: !!@operator)
      when "0" then line_start(row)
      when "^" then first_nonblank(row)
      when "$"
        inclusive = true
        ending = line_end([row + count - 1, last_row].min)
        ending > line_start([row + count - 1, last_row].min) ? previous_offset(ending) : ending
      when "j", "k", "up", "down", "ctrl-f", "ctrl-b", "ctrl-d", "ctrl-u"
        amount = case key
        when "ctrl-f", "ctrl-b" then [@editor.viewport_rows - 2, 1].max
        when "ctrl-d", "ctrl-u" then [@editor.viewport_rows / 2, 1].max
        else 1
        end
        amount *= -1 if %w[k up ctrl-b ctrl-u].include?(key)
        @goal_column ||= column_at(offset)
        linewise = true
        destination = (row + amount * count).clamp(0, last_row)
        return if destination == row
        offset_at(destination, @goal_column)
      when "G", "gg"
        linewise = true
        destination = key == "G" && !explicit ? last_row : count - 1
        first_nonblank(destination.clamp(0, last_row))
      when "w", "W", "b", "B", "e", "E", "ge", "gE", "ce", "cE"
        return if offset.zero? && %w[b B ge gE].include?(key)
        inclusive = %w[e E ge gE ce cE].include?(key)
        word_target(offset, key, count)
      when "{", "}"
        destination = row
        count.times do
          step = key == "}" ? 1 : -1
          destination += step
          destination += step while destination.between?(1, last_row - 1) && !@editor.buffer.line(destination).strip.empty?
          destination = destination.clamp(0, last_row)
        end
        line_start(destination)
      when "%"
        if explicit
          linewise = true
          first_nonblank(((last_row + 1) * count / 100.0).ceil.clamp(1, last_row + 1) - 1)
        else
          inclusive = true
          bracket_target(offset)
        end
      when ";", ","
        return unless @last_find
        char, kind = @last_find
        kind = {"f" => "F", "F" => "f", "t" => "T", "T" => "t"}.fetch(kind) if key == ","
        inclusive = %w[f t].include?(kind)
        find_character(char, kind, count, repeated: true)
      else return
      end
      target && [target, {inclusive: inclusive, linewise: linewise}]
    end

    def word_class(character, big)
      return :space if !character || character.match?(/\s/)
      big || character.match?(/[\p{Alnum}_]/) ? :word : :punctuation
    end
    def word_target(offset, kind, count)
      offset, ending = character_offset(offset), @editor.buffer.rope.bytesize
      last = previous_offset(ending)
      big = kind.include?("W") || kind.include?("B") || kind.include?("E")
      class_at = ->(position) { word_class(character(position), big) }
      line_break = ->(position) { character(position).include?("\n") }
      count.times do |iteration|
        case kind.downcase.delete_prefix("c")
        when "w"
          origin = offset
          initial = class_at.(offset)
          offset = next_offset(offset) while offset < ending && class_at.(offset) == initial && !line_break.(offset)
          while offset < ending && class_at.(offset) == :space
            break if offset > origin && line_break.(offset) && line_break.(previous_offset(offset))
            offset = next_offset(offset)
          end
        when "b"
          offset = previous_offset(offset)
          while offset.positive? && class_at.(offset) == :space
            break if line_break.(offset) && line_break.(previous_offset(offset))
            offset = previous_offset(offset)
          end
          initial = class_at.(offset)
          offset = previous_offset(offset) while initial != :space && offset.positive? && class_at.(previous_offset(offset)) == initial
        when "e"
          offset = next_offset(offset) if offset < last && !(kind.start_with?("c") && iteration.zero?)
          offset = next_offset(offset) while offset < last && class_at.(offset) == :space
          initial = class_at.(offset)
          offset = next_offset(offset) while offset < last && class_at.(next_offset(offset)) == initial
        when "ge"
          initial = class_at.(offset)
          offset = previous_offset(offset) while offset.positive? && class_at.(previous_offset(offset)) == initial
          offset = previous_offset(offset)
          offset = previous_offset(offset) while offset.positive? && class_at.(offset) == :space
        end
      end
      offset
    end

    def find_character(char, kind, count, repeated: false)
      return unless char.grapheme_clusters.length == 1
      offset = cursor_position
      row = row_at(offset)
      line = @editor.buffer.line(row).grapheme_clusters
      position = @editor.buffer.rope.byteslice(line_start(row)...offset).to_s.grapheme_clusters.length
      direction = %w[F T].include?(kind) ? -1 : 1
      position += direction if repeated && %w[t T].include?(kind)
      count.times do
        position += direction
        position += direction while position.between?(0, line.length - 1) && line[position] != char
        return unless position.between?(0, line.length - 1)
      end
      position -= direction if %w[t T].include?(kind)
      line_start(row) + line.take(position).join.bytesize
    end

    def bracket_target(offset)
      pairs = {"(" => ")", "[" => "]", "{" => "}"}
      first, _ending, characters, offsets = character_line(offset)
      index = offsets.bsearch_index { |value| value >= offset - first }
      index += 1 while index < characters.length && !"()[]{}\r\n".include?(characters[index])
      character = characters[index]
      return unless pairs.key?(character) || pairs.value?(character)
      offset = first + offsets[index]
      forward = pairs.key?(character)
      partner = forward ? pairs[character] : pairs.key(character)
      pattern, depth = Regexp.union(character, partner), 1
      loop do
        return if !forward && offset.zero?
        offset = forward ? source.byteindex(pattern, offset + 1) : source.byterindex(pattern, previous_boundary(offset))
        return unless offset
        next unless whole_character?(offset)
        depth += source.getbyte(offset) == character.ord ? 1 : -1
        return offset if depth.zero?
      end
    end

    def previous_boundary(offset)
      offset -= 1
      offset -= 1 while source.getbyte(offset) & 0xc0 == 0x80
      offset
    end

    # Whether an ASCII character stands alone, without a mark joined to it.
    def whole_character?(offset)
      return true if (source.getbyte(offset + 1) || 0) < 128 && (offset.zero? || source.getbyte(offset - 1) < 128)
      character_offset(offset) == offset && character(offset).bytesize == 1
    end

    def line_range(count)
      row = row_at(cursor_position)
      line_start(row)...([row + count, last_row + 1].min < @editor.buffer.line_count ? line_start([row + count, last_row + 1].min) : @editor.buffer.rope.bytesize)
    end

    def visual_ranges
      first, last = [@visual_anchor, @visual_head].minmax
      if @mode == :visual_line
        first_row, last = row_at(first), row_at(last)
        ending = last + 1 < @editor.buffer.line_count ? line_start(last + 1) : @editor.buffer.rope.bytesize
        [line_start(first_row)...ending]
      elsif @mode == :visual_block
        columns = block_columns
        (row_at(first)..row_at(last)).map do |row|
          beginning = offset_at(row, columns[0], insertion: true)
          ending = offset_at(row, columns[1] + 1, insertion: true)
          beginning...ending
        end
      else
        [first...next_offset(last)]
      end
    end

    def update_visual
      ranges = visual_ranges
      selections = ranges.each_with_index.map { |range, i| Selection.new(i, range.begin, range.end, nil) }
      @editor.set_selections(selections)
    end

    def cell_width(character, column)
      return @editor.tab_size - column % @editor.tab_size if character == "\t"
      [Tarazed::Grid.width(character), 1].max
    end

    def block_columns
      columns = [@visual_anchor, @visual_head].map { |offset| column_at(offset) }
      endings = [@visual_anchor, @visual_head].zip(columns).map { |offset, column| column + cell_width(character_at(offset), column) - 1 }
      [columns.min, endings.max]
    end

    # A rectangular edge can bisect a tab or a double-width glyph. Keep the
    # unselected cells as spaces while operating on the selected cell span.
    def block_slices
      left, right = block_columns
      right += 1
      first, last = [row_at(@visual_anchor), row_at(@visual_head)].minmax
      (first..last).map do |row|
        offset, column, begin_offset, end_offset = line_start(row), 0, nil, nil
        selected, prefix, suffix, cells = +"", +"", +"", 0
        @editor.buffer.line(row).each_grapheme_cluster do |character|
          width = cell_width(character, column)
          if column < right && column + width > left
            begin_offset ||= offset
            end_offset = offset + character.bytesize
            overlap = [column + width, right].min - [column, left].max
            cells += overlap
            selected << (overlap == width ? character : " " * overlap)
            prefix = " " * (left - column) if column < left
            suffix = " " * (column + width - right) if column + width > right
          end
          offset += character.bytesize
          column += width
        end
        {range: (begin_offset || offset)...(end_offset || offset), text: selected, prefix: prefix, suffix: suffix, row: row, width: cells}
      end
    end

    # Split by screen cells, not bytes; only a tab intersected by the insertion
    # edge is expanded. Vim pads before a bisected wide glyph without deleting it.
    def split_at_column(line, target, replace_wide: false, pad_wide: true)
      offset, column = 0, 0
      line.each_grapheme_cluster do |character|
        break if column >= target
        width = cell_width(character, column)
        if column + width > target
          padding = character == "\t" || pad_wide ? target - column : 0
          prefix = line.byteslice(0, offset) + " " * padding
          suffix = if character == "\t" || replace_wide
            " " * (column + width - target) + line.byteslice(offset + character.bytesize..)
          else
            line.byteslice(offset..)
          end
          return [prefix, suffix]
        end
        offset += character.bytesize
        column += width
      end
      [line.byteslice(0, offset) + " " * [target - column, 0].max, line.byteslice(offset..)]
    end
  end
end
