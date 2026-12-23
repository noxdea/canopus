# frozen_string_literal: true

require_relative "selection"

module Canopus
  class Editor
    DEFAULT_CLOSING_PAIRS = {"(" => ")", "[" => "]", "{" => "}", '"' => '"', "'" => "'"}.freeze
    attr_reader :buffer, :display_map, :selections, :scroll_x, :scroll_y
    attr_accessor :tab_size, :use_tabs, :auto_pairs, :closing_pairs, :composition, :viewport_rows, :relative_line_numbers

    def initialize(buffer = Buffer.new, wrap_width: nil, tab_size: 4)
      @buffer, @next_selection = buffer, 0
      @tab_size, @use_tabs, @auto_pairs, @closing_pairs = tab_size, false, true, DEFAULT_CLOSING_PAIRS
      @display_map = DisplayMap.new(buffer, wrap_width: wrap_width, tab_size: tab_size)
      @scroll_x, @scroll_y, @viewport_rows = 0, 0, 30
      select(0)
      @subscription = buffer.on_edit do |patch|
        @display_map.block_map.blocks.values.each { |block| @display_map.remove_block(block.id) if block.kind == :git_diff }
        previous = @selections
        @selections = @selections.map { |s| Selection.new(s.id, patch.map_offset(s.anchor), patch.map_offset(s.head), s.goal) }.freeze
        notify_selection if @selections != previous
      end
    end
    def dispose
      @subscription.detach
      @selection_listeners&.clear
      @display_map.dispose
      @language_document&.dispose
      clear_snippet
    end
    def language_document = @language_document ||= Language::Document.new(@buffer)
    def language=(definition)
      @language_document&.dispose
      @language_document = Language::Document.new(@buffer, definition: definition)
    end
    def primary = @selections.last
    def select(first, last = first, add: false)
      @buffer.rope.point_at(first)
      @buffer.rope.point_at(last)
      selection = Selection.new(@next_selection, first, last, nil)
      @next_selection += 1
      set_selections(add ? [*@selections, selection] : [selection])
      self
    end

    def on_selection(&listener)
      raise ArgumentError, "selection listener required" unless listener
      (@selection_listeners ||= []) << listener
      Zaniah::Subscription.new { @selection_listeners.delete(listener) }
    end

    def set_selections(selections, merge: true)
      previous = @selections
      unless merge
        @selections = ordered_selections(selections).freeze
        @buffer.selections = @selections
        notify_selection if @selections != previous
        return @selections
      end
      @selections = merged_selections(selections).freeze
      @buffer.selections = @selections
      notify_selection if @selections != previous
      @selections
    end

    def insert_text(text, auto_indent: true, pair: true)
      raise ArgumentError, "text must be UTF-8" unless text.is_a?(String) && text.valid_encoding?
      if pair && @auto_pairs && (@closing_pairs.key?(text) || @closing_pairs.value?(text))
        contexts = cursor_contexts
        if contexts && @closing_pairs.value?(text) && contexts.all? { |_, after| after.start_with?(text) }
          return move(:right) # Type over a closer instead of doubling it.
        end
        closer = @closing_pairs[text]
        closer = nil if contexts&.any? do |before, after|
          after.match?(/\A[[:word:]]/) || (closer == text && before.match?(/[[:word:]]\z/))
        end
      end
      texts = merged_selections(@selections, touching: false).map do |selection|
        if text == "\n" && auto_indent
          @buffer.line_ending + newline_indent(selection.start)
        elsif closer
          text + @buffer.rope.byteslice(selection.range).to_s + closer
        else
          text
        end
      end
      replace_selections(texts, kind: :typing, group: true, cursor_back: closer ? closer.bytesize : 0)
      reveal_cursor
    end

    def replace_selections(texts, kind: :edit, group: false, cursor_back: 0, before_selections: @selections)
      selections = merged_selections(@selections, touching: false)
      if texts.is_a?(Array)
        unless [@selections.length, selections.length].include?(texts.length)
          raise ArgumentError, "one text per selection required"
        end
        if selections.length != @selections.length
          raise ArgumentError, "overlapping selections require the same text" unless texts.uniq.length == 1
          texts = texts.first
        end
      end
      texts = Array.new(selections.length, texts) if texts.is_a?(String)
      raise ArgumentError, "one text per selection required" unless texts.length == selections.length
      changes = selections.zip(texts).map { |selection, text| [selection.range, text] }
      @buffer.selections = before_selections
      delta = 0
      after = selections.zip(texts).map do |selection, text|
        ending = selection.start + delta + text.bytesize - cursor_back
        delta += text.bytesize - (selection.end - selection.start)
        Selection.new(selection.id, ending, ending, nil)
      end
      after = merged_selections(after)
      @buffer.edit(changes, kind: kind, selections: after, before_selections: before_selections, group: group)
      set_selections(after, merge: false)
    end

    def delete_backward(pair: true)
      before = @selections
      closer = empty_pair_closer if pair && @auto_pairs
      set_selections(@selections.map do |s|
        s.empty? ? Selection.new(s.id, horizontal(s.head, -1), s.head + closer.to_s.bytesize, nil) : s
      end)
      replace_selections("", kind: :backspace, group: true, before_selections: before)
      reveal_cursor
    end
    def delete_forward
      before = @selections
      set_selections(@selections.map do |s|
        s.empty? ? Selection.new(s.id, s.head, horizontal(s.head, 1), nil) : s
      end)
      replace_selections("", kind: :delete, group: true, before_selections: before)
    end
    def undo
      clear_snippet
      return false unless @buffer.undo
      set_selections(@buffer.selections, merge: false)
      reveal_cursor
      true
    end
    def redo
      clear_snippet
      return false unless @buffer.redo
      set_selections(@buffer.selections, merge: false)
      reveal_cursor
      true
    end

    def move(direction, extend: false, count: 1)
      next_selections = @selections.map do |selection|
        position, goal = selection.head, selection.goal
        if !extend && !selection.empty? && [:left, :right].include?(direction)
          position = direction == :left ? selection.start : selection.end
        else
          count.times do
            point = @display_map.to_display(position)
            row = @display_map.row(point.row)
            case direction
            when :left, :right
              position = horizontal(position, direction == :left ? -1 : 1)
              goal = nil
            when :up, :down, :page_up, :page_down
              goal ||= point.column
              amount = [:page_up, :page_down].include?(direction) ? @viewport_rows : 1
              amount *= -1 if [:up, :page_up].include?(direction)
              target_row = (point.row + amount).clamp(0, @display_map.row_count - 1)
              position = @display_map.to_buffer(DisplayPoint.new(target_row, goal))
            when :line_start
              position = @buffer.rope.respond_to?(:lazy?) ? @buffer.rope.line_start(point.row) : @display_map.to_buffer(DisplayPoint.new(point.row, 0)); goal = nil
            when :line_end
              position = @buffer.rope.respond_to?(:lazy?) ? @buffer.rope.line_end(point.row) : @display_map.to_buffer(DisplayPoint.new(point.row, row.text.length)); goal = nil
            when :file_start then position = 0; goal = nil
            when :file_end then position = @buffer.rope.bytesize; goal = nil
            when :word_left, :word_right
              position = word(position, direction == :word_left ? -1 : 1); goal = nil
            when :paragraph_up, :paragraph_down
              target = point.row
              step = direction == :paragraph_up ? -1 : 1
              loop do
                target += step
                break if target <= 0 || target >= @display_map.row_count - 1 || @display_map.row(target).text.strip.empty?
              end
              position = @display_map.to_buffer(DisplayPoint.new(target.clamp(0, @display_map.row_count - 1), 0))
            else raise ArgumentError, "unknown movement #{direction}"
            end
          end
        end
        Selection.new(selection.id, extend ? selection.anchor : position, position, goal)
      end
      set_selections(next_selections)
      reveal_cursor
    end

    def select_all = select(0, @buffer.rope.bytesize)
    def select_matches(pattern, **options)
      matches = search(pattern, **options)
      return matches if matches.empty?
      selections = matches.map do |range|
        selection = Selection.new(@next_selection, range.begin, range.end, nil)
        @next_selection += 1
        selection
      end
      set_selections(selections, merge: false)
      reveal_cursor
      matches
    end
    # Select the neighbouring match, wrapping at either end, and return its index.
    def select_match(matches, reverse: false)
      return if matches.empty?
      current = primary.range
      index = if reverse
        matches.rindex { |range| range.end <= current.begin && range != current } || matches.length - 1
      else
        matches.index { |range| range.begin >= current.end && range != current } || 0
      end
      select(matches[index].begin, matches[index].end)
      reveal_cursor
      index
    end
    def go_to(line, column = 1)
      rope = @buffer.rope
      row = (line - 1).clamp(0, rope.line_count - 1)
      offset = begin
        rope.offset_at(Denebola::Point.new(row, [column - 1, 0].max))
      rescue RangeError
        rope.line_start(row) + @buffer.line(row).bytesize
      end
      select(offset)
      reveal_cursor
    end
    def select_next_occurrence(all: false)
      if primary.empty?
        range = word_range(primary.head)
        select(range.begin, range.end)
      end
      needle = @buffer.rope.byteslice(primary.range).to_s.b
      return if needle.empty?
      text = @buffer.text.b
      cursor, matches = 0, []
      while (found = text.index(needle, cursor))
        matches << (found...(found + needle.bytesize))
        cursor = found + needle.bytesize
      end
      selected = @selections.reject(&:empty?)
      matches.reject! do |range|
        overlap = selected.bsearch { |selection| selection.end > range.begin }
        overlap && overlap.start < range.end
      end
      matches = [matches.find { |range| range.begin >= primary.end } || matches.first].compact unless all
      added = matches.map do |range|
        selection = Selection.new(@next_selection, range.begin, range.end, nil)
        @next_selection += 1
        selection
      end
      # Neighbouring occurrences stay separate selections, so each is replaced.
      set_selections(merged_selections([*@selections, *added], touching: false), merge: false)
      reveal_cursor(added.last.head) unless all || added.empty?
    end

    # The word around an offset, or the run of spaces or symbols when no word
    # touches it. Never crosses a line.
    def word_range(offset)
      rope = @buffer.rope
      row = rope.point_at(offset).row
      local = offset - rope.line_start(row)
      line, base = rope.respond_to?(:lazy?) ? rope.line_window(row, from: [local - 8192, 0].max) : [@buffer.line(row), 0]
      before, after = line.byteslice(0, local - base), line.byteslice(local - base..)
      nearest = after[0] || before[-1]
      boundary = if before.match?(/[[:word:]]\z/) || after.match?(/\A[[:word:]]/) then /[^[:word:]]/
      elsif nearest&.match?(/[[:space:]]/) then /[^[:space:]]/
      else /[[:word:][:space:]]/
      end
      left = before[((before.rindex(boundary) || -1) + 1)..]
      right = after[0...(after.index(boundary) || after.length)]
      (offset - left.bytesize)...(offset + right.bytesize)
    end

    def line_range(offset)
      rope = @buffer.rope
      row = rope.point_at(offset).row
      rope.line_start(row)...(row + 1 < rope.line_count ? rope.line_start(row + 1) : rope.bytesize)
    end

    def rectangle(first, last)
      selections = BlockSelection.new(first, last).filter_map do |anchor, head|
        next unless @display_map.row(anchor.row).kind == :text
        selection = Selection.new(@next_selection, @display_map.to_buffer(anchor), @display_map.to_buffer(head), nil)
        @next_selection += 1
        selection
      end
      return if selections.empty?
      set_selections(selections, merge: false)
    end
    def add_cursor(direction)
      raise ArgumentError, "cursor direction must be up or down" unless %i[up down].include?(direction)
      edge = @selections.public_send(direction == :up ? :min_by : :max_by) { |selection| @display_map.to_display(selection.head).row }
      point = @display_map.to_display(edge.head)
      row = point.row + (direction == :up ? -1 : 1)
      column = edge.goal || point.column
      offset = nil
      loop do
        return unless row.between?(0, @display_map.row_count - 1)
        unless @display_map.row(row).kind == :text
          row += direction == :up ? -1 : 1
          next
        end
        offset = @display_map.to_buffer(DisplayPoint.new(row, column))
        break unless @selections.any? { |selection| selection.empty? && selection.head == offset }
        row += direction == :up ? -1 : 1
      end

      selection = Selection.new(@next_selection, offset, offset, column)
      @next_selection += 1
      set_selections([*@selections, selection], merge: false)
    end
    def add_cursors_to_selected_lines(edge)
      raise ArgumentError, "line edge must be start or end" unless %i[start end].include?(edge)
      selections = selected_rows.map do |row|
        start = @buffer.rope.line_start(row)
        offset = edge == :start ? start : start + @buffer.line(row).bytesize
        selection = Selection.new(@next_selection, offset, offset, nil)
        @next_selection += 1
        selection
      end
      set_selections(selections, merge: false)
    end
    def indent(outdent: false)
      change_lines(:indent) do |line|
        outdent ? line.sub(/\A(?:\t| {1,#{@tab_size}})/, "") : (@use_tabs ? "\t" : " " * @tab_size) + line
      end
    end
    def toggle_comment(prefix: "#", suffix: nil)
      return if prefix.empty?
      suffix ||= case prefix
      when "/*" then "*/"
      when "<!--" then "-->"
      end
      rows = selected_rows
      uncomment = rows.all? do |row|
        line = @buffer.line(row).strip
        line.start_with?(prefix) && (!suffix || line.end_with?(suffix))
      end
      if suffix && !uncomment && rows.any? { |row| @buffer.line(row).include?(suffix) }
        raise Error, "cannot wrap a line containing the closing comment delimiter #{suffix}"
      end
      change_lines(:comment) do |line|
        if uncomment
          value = line.sub(/\A([ \t]*)#{Regexp.escape(prefix)} ?/, '\1')
          suffix ? value.sub(/ ?#{Regexp.escape(suffix)}([ \t]*)\z/, '\1') : value
        elsif suffix
          line.sub(/\A([ \t]*)(.*?)([ \t]*)\z/) { "#{Regexp.last_match(1)}#{prefix} #{Regexp.last_match(2)} #{suffix}#{Regexp.last_match(3)}" }
        else
          line.sub(/\A([ \t]*)/, "\\1#{prefix} ")
        end
      end
    end
    def duplicate_lines
      rope = @buffer.rope
      changes = selected_rows.slice_when { |row, following| following != row + 1 }.map do |rows|
        first, last = rope.line_start(rows.first), rows.last + 1
        ending = last < rope.line_count ? rope.line_start(last) : rope.bytesize
        value = rope.byteslice(first...ending).to_s
        value = @buffer.line_ending + value if last == rope.line_count
        [ending...ending, value]
      end
      edit(changes, kind: :duplicate)
    end
    def move_lines(direction)
      raise ArgumentError, "line direction must be up or down" unless %i[up down].include?(direction)
      first, last = selected_rows.minmax
      step = direction == :up ? -1 : 1
      return if step.negative? ? first.zero? : last + 1 >= @buffer.line_count
      rope = @buffer.rope
      from, to = step.negative? ? [first - 1, last] : [first, last + 1]
      rows, endings = [], []
      (from..to).each do |row|
        text = @buffer.line(row)
        ending = row + 1 < rope.line_count ? rope.line_start(row + 1) : rope.bytesize
        body_end = rope.line_start(row) + text.bytesize
        rows << text
        endings << rope.byteslice(body_end, ending - body_end).to_s
      end
      # Move contents while preserving the separators at each row, including
      # mixed CRLF/LF/Unicode endings and an unterminated final row.
      rows.rotate!(-step)
      start = rope.line_start(from)
      previous_end = from.positive? ? rope.line_start(from - 1) + @buffer.line(from - 1).bytesize : 0
      trailing_cr = from.positive? && rope.byteslice(previous_end, start - previous_end).to_s == "\r"
      replacement = +""
      rows.each_with_index do |text, index|
        ending = endings[index]
        # An empty moved row can put CR beside LF. Keep two logical breaks by
        # expanding that LF to CRLF instead of silently merging the rows.
        replacement << text
        replacement << "\r" if text.empty? && trailing_cr && ending == "\n"
        replacement << ending
        trailing_cr = ending == "\r"
      end
      finish = to + 1 < rope.line_count ? rope.line_start(to + 1) : rope.bytesize
      changes = [[start...finish, replacement]]
      after = rope.apply_edits(changes)
      move = lambda do |offset|
        row = rope.point_at(offset).row
        target = row + step
        next after.bytesize if target >= after.line_count
        column = row > last ? 0 : [offset - rope.line_start(row), after.line(target).bytesize].min
        after.line_start(target) + column
      end
      selections = @selections.map { |selection| Selection.new(selection.id, move.call(selection.anchor), move.call(selection.head), selection.goal) }
      @buffer.edit(changes, kind: :move_lines, selections: selections, before_selections: @selections)
      set_selections(selections)
    end
    def self.search_pattern(pattern, case_sensitive: true, whole_word: false)
      source = pattern.is_a?(Regexp) ? pattern.source : Regexp.escape(pattern)
      source = "\\b(?:#{source})\\b" if whole_word
      flags = (pattern.is_a?(Regexp) ? pattern.options : 0) | (case_sensitive ? 0 : Regexp::IGNORECASE)
      Regexp.new(source, flags, timeout: pattern.is_a?(Regexp) && pattern.timeout || 0.25)
    end
    def search(pattern, case_sensitive: true, whole_word: false, range: nil)
      regex = self.class.search_pattern(pattern, case_sensitive: case_sensitive, whole_word: whole_word)
      base = range ? range.begin : 0
      source = range ? @buffer.rope.byteslice(range).to_s : @buffer.text
      matches = []
      Canopus.with_regexp_timeout(regex) do
        source.to_enum(:scan, regex).each do
          found = Regexp.last_match
          matches << ((base + found.bytebegin(0))...(base + found.byteend(0)))
        end
      end
      matches
    end
    def replacement_edits(pattern, replacement, case_sensitive: true, whole_word: false, range: nil)
      regex = self.class.search_pattern(pattern, case_sensitive: case_sensitive, whole_word: whole_word)
      source = range ? @buffer.rope.byteslice(range).to_s : @buffer.text
      base = range ? range.begin : 0
      Canopus.with_regexp_timeout(regex) do
        source.to_enum(:scan, regex).map do
          found = Regexp.last_match
          value = replacement.gsub(/\\(?:([0-9&`'+\\])|k<([^>]*)(>)?)/) do
            escape, name, closing = Regexp.last_match.captures
            if name
              raise RuntimeError, "invalid group name reference format" unless closing
              found[name].to_s
            else
              case escape
              when "0", "&" then found[0]
              when "`" then found.pre_match
              when "'" then found.post_match
              when "+" then found.captures.reverse.find(&:itself).to_s
              when "\\" then "\\"
              else found.names.empty? ? found[escape.to_i].to_s : ""
              end
            end
          end
          [(base + found.bytebegin(0))...(base + found.byteend(0)), value]
        end
      end
    end
    def replace_all(pattern, replacement, **options)
      changes = replacement_edits(pattern, replacement, **options)
      edit(changes, kind: :replace)
      changes.length
    end

    # Apply externally computed edits with the same selection history as typing.
    def edit(changes, kind: :edit)
      return if changes.empty?
      # Only offsets are mapped, so the edited rope is not built here as well.
      patch = Patch.new(@buffer.rope, @buffer.rope, changes)
      selections = @selections.map do |s|
        head = patch.map_offset(s.head)
        # A cursor stays a cursor instead of selecting the text that replaced its surroundings.
        Selection.new(s.id, s.empty? ? head : patch.map_offset(s.anchor, bias: :left), head, nil)
      end
      selections = merged_selections(selections)
      @buffer.edit(changes, kind: kind, selections: selections, before_selections: @selections)
      set_selections(selections)
    end

    def scroll(dx: 0, dy: 0)
      @scroll_x = [@scroll_x + dx, 0].max
      @scroll_y = (@scroll_y + dy).clamp(0, [@display_map.row_count - @viewport_rows, 0].max)
    end
    def reveal_cursor(offset = primary.head)
      row = @display_map.to_display(offset).row
      @scroll_y = row if row < @scroll_y
      @scroll_y = row - @viewport_rows + 1 if row >= @scroll_y + @viewport_rows
      @scroll_y = [@scroll_y, 0].max
    end

    private
    # Line text on both sides of every cursor; nil while text is selected.
    def cursor_contexts
      return if @buffer.read_only || !@selections.all?(&:empty?)
      @selections.map do |selection|
        row = @buffer.rope.point_at(selection.head).row
        line, local = @buffer.line(row), selection.head - @buffer.rope.line_start(row)
        [line.byteslice(0, local), line.byteslice(local..)]
      end
    end

    def empty_pair_closer
      contexts = cursor_contexts
      contexts && @closing_pairs.find do |opener, closer|
        contexts.all? { |before, after| before.end_with?(opener) && after.start_with?(closer) }
      end&.last
    end

    def notify_selection
      @selection_listeners&.dup&.each do |listener|
        listener.call(@selections)
      rescue StandardError => error
        begin
          warn "Canopus selection notification failed: #{error.message}"
        rescue StandardError
          nil
        end
      end
    end

    def merged_selections(selections, touching: !snippet_active?)
      ordered_selections(selections).each_with_object([]) do |selection, merged|
        if merged.last && (selection.start < merged.last.end || (touching && selection.start == merged.last.end))
          previous = merged.pop
          merged << Selection.new(previous.id, previous.start, [previous.end, selection.end].max, selection.goal)
        else
          merged << selection
        end
      end
    end
    def ordered_selections(selections)
      selections.each_with_index.sort_by { |selection, index| [selection.start, index] }.map!(&:first)
    end
    def horizontal(offset, direction)
      if @buffer.rope.respond_to?(:lazy?)
        rope = @buffer.rope
        point = rope.point_at(offset)
        start, ending = rope.line_start(point.row), rope.line_end(point.row)
        if direction.negative?
          return point.row.zero? ? 0 : rope.line_end(point.row - 1) if offset == start
          size = 8192
          loop do
            text, local = rope.line_window(point.row, from: [offset - start - size, 0].max, max_bytes: size + 4)
            clusters = text.byteslice(0, offset - start - local).grapheme_clusters
            return offset - (clusters.last&.bytesize || 0) if local.zero? || clusters.length > 1
            size *= 2
          end
        end
        return point.row + 1 < rope.line_count ? rope.line_start(point.row + 1) : ending if offset >= ending
        size = 8192
        loop do
          text, = rope.line_window(point.row, from: offset - start, max_bytes: size)
          following = text.each_grapheme_cluster.first
          return offset + following.bytesize if following.bytesize < text.bytesize || offset + text.bytesize == ending
          size *= 2
        end
      end
      point = @display_map.to_display(offset)
      line = @display_map.row(point.row).text
      if direction.negative?
        return @display_map.to_buffer(DisplayPoint.new(point.row - 1, @display_map.row(point.row - 1).text.length)) if point.column.zero? && point.row.positive?
        previous = line[0...point.column].grapheme_clusters.last
        column = point.column - (previous&.length || 0)
      else
        return @display_map.to_buffer(DisplayPoint.new(point.row + 1, 0)) if point.column >= line.length && point.row + 1 < @display_map.row_count
        following = line[point.column..].grapheme_clusters.first
        column = point.column + (following&.length || 0)
      end
      @display_map.to_buffer(DisplayPoint.new(point.row, column), bias: direction.negative? ? :left : :right)
    end
    def word(offset, direction)
      return lazy_word(offset, direction) if @buffer.rope.respond_to?(:lazy?)
      point = @buffer.rope.point_at(offset)
      line = @buffer.line(point.row)
      if direction.negative?
        prefix = line[0...point.column]
        match = prefix[/[\p{Alnum}_]+[^\p{Alnum}_]*\z|[^\p{Alnum}_]+\z/]
        match ? offset - match.bytesize : horizontal(offset, -1)
      else
        suffix = line[point.column..]
        match = suffix[/\A(?:[\p{Alnum}_]+[^\p{Alnum}_]*|[^\p{Alnum}_]+)/]
        match ? offset + match.bytesize : horizontal(offset, 1)
      end
    end
    def lazy_word(offset, direction)
      rope = @buffer.rope
      point = rope.point_at(offset)
      start, ending = rope.line_start(point.row), rope.line_end(point.row)
      return horizontal(offset, direction) if direction.negative? ? offset == start : offset == ending
      phase = nil
      loop do
        text, local = rope.line_window(point.row, from: direction.negative? ? [offset - start - 8192, 0].max : offset - start)
        chars = direction.negative? ? text.byteslice(0, offset - start - local).each_char.to_a.reverse_each : text.each_char
        chars.each do |char|
          word = /[\p{Alnum}_]/.match?(char)
          current = direction.negative? ? !word : word
          return offset if phase == false && current
          phase = current if phase.nil? || !current
          offset += direction * char.bytesize
        end
        return offset if offset == start || offset == ending
      end
    end
    def selected_rows
      @selections.flat_map { |selection| rows_of(selection).to_a }.uniq.sort
    end
    def common_bytes(left, right) = left.zip(right).take_while { |one, other| one == other }.sum { |char, _| char.bytesize }
    def newline_indent(offset)
      indent = language_document.indent_for(offset, tab_size: @tab_size, use_tabs: @use_tabs)
      if language_document.definition == Language::PLAIN
        point = @buffer.rope.point_at(offset)
        before = @buffer.line(point.row)[0, point.column]
        indent += @use_tabs ? "\t" : " " * @tab_size if before.rstrip.end_with?("{", "[", "(")
      end
      indent
    end
    def change_lines(kind)
      changes = selected_rows.filter_map do |row|
        start = @buffer.rope.line_start(row)
        value = @buffer.line(row)
        changed = yield(value)
        next if changed == value
        # Replace only what differs, so that a cursor in the rest of the line keeps its place.
        head = common_bytes(value.each_char, changed.each_char)
        value, changed = [value, changed].map { |text| text.byteslice(head..) }
        tail = common_bytes(value.each_char.reverse_each, changed.each_char.reverse_each)
        [(start + head)...(start + head + value.bytesize - tail), changed.byteslice(0, changed.bytesize - tail)]
      end
      edit(changes, kind: kind)
    end
  end
end

require_relative "editor/line_editable"
require_relative "editor/snippet_expandable"
Canopus::Editor.include Canopus::Editor::LineEditable
Canopus::Editor.include Canopus::Editor::SnippetExpandable
