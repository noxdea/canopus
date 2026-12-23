# frozen_string_literal: true

module Canopus
  # Editing commands that act on whole lines, words, and brackets.
  module Editor::LineEditable
    # Delete the selection, or from the cursor to where +movement+ would go.
    def delete_to(movement)
      before = @selections
      if before.all?(&:empty?)
        move(movement, extend: true)
        # At a line edge there is nothing left on the line; join with the neighbour.
        move({line_start: :left, line_end: :right}.fetch(movement, movement), extend: true) if @selections.all?(&:empty?)
      end
      replace_selections("", kind: :delete, before_selections: before)
      reveal_cursor
    end

    def delete_lines
      rope = @buffer.rope
      changes = selected_row_runs.map do |rows|
        range = line_range(rope.line_start(rows.first)).begin...line_range(rope.line_start(rows.last)).end
        # The last line has no separator of its own, so remove the one before it.
        if rows.last + 1 == rope.line_count && rows.first.positive?
          range = (rope.line_start(rows.first - 1) + @buffer.line(rows.first - 1).bytesize)...range.end
        end
        [range, ""]
      end
      edit(changes, kind: :delete_lines)
      reveal_cursor
    end

    def insert_line(direction)
      before, rope = @selections, @buffer.rope
      rows = before.map { |selection| rope.point_at(selection.head).row }.uniq
      if direction == :above
        texts = rows.sort.map { |row| @buffer.line(row)[/\A[ \t]*/] + @buffer.line_ending }
        set_selections(rows.map { |row| cursor_at(rope.line_start(row)) }, merge: false)
        replace_selections(texts, kind: :insert_line, cursor_back: @buffer.line_ending.bytesize, before_selections: before)
      elsif direction == :below
        set_selections(rows.map { |row| cursor_at(rope.line_start(row) + @buffer.line(row).bytesize) }, merge: false)
        replace_selections(@selections.map { |selection| @buffer.line_ending + newline_indent(selection.start) }, kind: :insert_line, before_selections: before)
      else
        raise ArgumentError, "line direction must be above or below"
      end
      reveal_cursor
    end

    # Join the selected lines, or the current line with the next one.
    def join_lines
      rope = @buffer.rope
      joints = @selections.flat_map do |selection|
        rows = rows_of(selection)
        (rows.first...[rows.last, rows.first + 1].max).to_a
      end
      runs = consecutive(joints.uniq.sort.reject { |row| row + 1 >= rope.line_count })
      changes = runs.flat_map do |rows|
        first = rows.first
        ending = rope.line_start(first) + @buffer.line(first).rstrip.bytesize
        blank = @buffer.line(first).strip.empty?
        # Each gap is a change of its own, so that cursors in the text around it stay in place.
        gaps = (first + 1..rows.last + 1).filter_map do |row|
          line = @buffer.line(row)
          next if line.strip.empty?
          gap = [ending...(rope.line_start(row) + line.bytesize - line.lstrip.bytesize), blank ? "" : " "]
          ending, blank = rope.line_start(row) + line.rstrip.bytesize, false
          gap
        end
        last = rope.line_start(rows.last + 1) + @buffer.line(rows.last + 1).bytesize
        last > ending ? [*gaps, [ending...last, ""]] : gaps
      end
      edit(changes, kind: :join_lines)
      reveal_cursor
    end

    # Sort each selected block, or every line when no block is selected.
    def sort_lines(descending: false)
      runs = @selections.map { |selection| rows_of(selection) }.select { |rows| rows.size > 1 }
      if runs.empty?
        last = @buffer.line_count - 1
        runs = [0..(@buffer.line(last).empty? ? last - 1 : last)]
      end
      # Blocks that share a line are one block.
      blocks = runs.slice_when { |rows, following| following.first > rows.last }
      changes = blocks.map { |shared| shared.first.first..shared.last.last }.flat_map do |rows|
        lines = rows.map { |row| @buffer.line(row) }
        sorted = descending ? lines.sort.reverse : lines.sort
        rows.each_with_index.filter_map do |row, index|
          start = @buffer.rope.line_start(row)
          [start...(start + lines[index].bytesize), sorted[index]] unless sorted[index] == lines[index]
        end
      end
      edit(changes, kind: :sort_lines)
    end

    # Change the case of each selection, or of the word at each cursor.
    def transform_case(mode)
      transform = {upper: :upcase.to_proc, lower: :downcase.to_proc,
        title: ->(text) { text.gsub(/[[:alpha:]][[:alnum:]'’]*/, &:capitalize) }}.fetch(mode) do
        raise ArgumentError, "case must be upper, lower, or title"
      end
      ranges = @selections.map { |selection| selection.empty? ? word_range(selection.head) : selection.range }
      ranges = ranges.each_with_object([]) { |range, kept| kept << range unless kept.last && range.begin < kept.last.end }
      changes = ranges.filter_map do |range|
        text = @buffer.rope.byteslice(range).to_s
        changed = transform.call(text)
        [range, changed] unless changed == text
      end
      edit(changes, kind: :transform_case)
    end

    # Extend each selection to whole lines, and by one more line when repeated.
    def select_lines
      set_selections(@selections.map do |selection|
        Selection.new(selection.id, line_range(selection.start).begin, line_range(selection.end).end, nil)
      end)
      reveal_cursor
    end

    # Move to the bracket that matches the one at the cursor, or to the end of
    # the brackets around it.
    def go_to_bracket
      targets = @selections.map do |selection|
        head = selection.head
        pair = language_document.bracket_at(head) || (head.positive? && language_document.bracket_at(head - 1))
        next pair.begin == head || pair.begin == head - 1 ? pair.end - 1 : pair.begin if pair
        around = language_document.brackets.select { |item| item.open_range.begin < head && head <= item.close_range.begin }
        around.max_by { |item| item.open_range.begin }&.close_range&.begin || head
      end
      set_selections(@selections.zip(targets).map { |selection, target| Selection.new(selection.id, target, target, nil) })
      reveal_cursor
    end

    private

    def cursor_at(offset)
      selection = Selection.new(@next_selection, offset, offset, nil)
      @next_selection += 1
      selection
    end

    def consecutive(rows) = rows.slice_when { |row, following| following != row + 1 }.to_a

    def rows_of(selection)
      first, last = @buffer.rope.point_at(selection.start).row, @buffer.rope.point_at(selection.end).row
      last -= 1 if !selection.empty? && last > first && selection.end == @buffer.rope.line_start(last)
      first..last
    end

    def selected_row_runs = consecutive(selected_rows)
  end
end
