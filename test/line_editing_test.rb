# frozen_string_literal: true

require_relative "test_helper"

class LineEditingTest < Minitest::Test
  def teardown = @editor&.dispose

  # "|" marks a cursor, and "<" and ">" enclose a selection.
  def edit(marked, language: nil)
    offsets, text = [], +""
    marked.each_char { |char| "|<>".include?(char) ? offsets << [char, text.bytesize] : text << char }
    @editor&.dispose
    @editor = Canopus::Editor.new(Canopus::Buffer.new(text))
    @editor.language = language if language
    starts = offsets.reject { |mark, _| mark == ">" }
    ends = offsets.reject { |mark, _| mark == "<" }
    @editor.set_selections(starts.zip(ends).each_with_index.map { |((_, first), (_, last)), index| Canopus::Selection.new(index, first, last, nil) })
    yield @editor
    result = @editor.buffer.text.b
    @editor.selections.reverse_each do |selection|
      if selection.empty?
        result.insert(selection.head, "|")
      else
        result.insert(selection.end, ">").insert(selection.start, "<")
      end
    end
    result.force_encoding(Encoding::UTF_8)
  end

  def assert_edit(expected, marked, **options, &block)
    assert_equal expected, edit(marked, **options, &block)
    before, selections = marked.delete("|<>"), @editor.selections
    return if @editor.buffer.text == before
    @editor.undo
    assert_equal before, @editor.buffer.text, "one undo restores the text"
    @editor.redo
    assert_equal selections.map(&:range), @editor.selections.map(&:range)
  end

  def test_deletes_lines
    assert_edit("a\n|c\n", "a\nb|b\nc\n", &:delete_lines)
    assert_edit("|d", "<a\nb>\nc|\nd", &:delete_lines)
    assert_edit("a|", "a\r\nb|", &:delete_lines)
    assert_edit("|", "on|ly", &:delete_lines)
    assert_edit("|b\n|d\n", "a|\nb\n日|本\nd\n", &:delete_lines)
  end

  def test_joins_lines
    assert_edit("a |b\nc", "a|  \n  b\nc", &:join_lines)
    assert_edit("<a b c>\nd", "<a\n\n  b\nc>\nd", &:join_lines)
    assert_edit("x |y", "x|\r\n\ty", &:join_lines)
    assert_edit("|y", "|\n  y", &:join_lines)
    assert_edit("a|", "a|\n  ", &:join_lines)
    assert_edit("last|", "last|", &:join_lines)
  end

  def test_inserts_lines_with_indentation
    assert_edit("  a\n  |\nb", "  |a\nb") { |editor| editor.insert_line(:below) }
    assert_edit("  |\n  a\nb", "  a|\nb") { |editor| editor.insert_line(:above) }
    assert_edit("f(\n    |\n)", "|f(\n)") { |editor| editor.insert_line(:below) }
    assert_edit("|\na\n|\nb", "a|\nb|") { |editor| editor.insert_line(:above) }
    assert_edit("a\r\n|\r\nb", "a|\r\nb") { |editor| editor.insert_line(:below) }
    assert_raises(ArgumentError) { @editor.insert_line(:beside) }
  end

  def test_sorts_selected_blocks_or_the_document
    assert_equal "a\nb\nc\n", edit("|c\na\nb\n", &:sort_lines).delete("|")
    assert_equal "b\r\nc\na", edit("<c\r\nb>\na", &:sort_lines).delete("<>")
    assert_equal "c\nb\na", edit("|a\nc\nb") { |editor| editor.sort_lines(descending: true) }.delete("|")
    assert_equal "a\nb\nc\nd\n", edit("<b\na>\n<d\nc>\n", &:sort_lines).delete("<>")
    assert_equal "c\nd\na\nb\n", edit("<d\nc>\n<b\na>\n", &:sort_lines).delete("<>")
  end

  def test_changes_case
    assert_edit("one TWO| three", "one t|wo three") { |editor| editor.transform_case(:upper) }
    assert_edit("<ÉTÉ> x", "<été> x") { |editor| editor.transform_case(:upper) }
    assert_edit("<Don't Stop>", "<don't STOP>") { |editor| editor.transform_case(:title) }
    assert_edit("ab|", "A|B") { |editor| editor.transform_case(:lower) }
    assert_equal "FOO", edit("f|o|o") { |editor| editor.transform_case(:upper) }.delete("|")
    assert_raises(ArgumentError) { @editor.transform_case(:snake) }
  end

  def test_selects_one_more_line_each_time
    assert_edit("<a\n>b\nc", "|a\nb\nc", &:select_lines)
    assert_edit("<a\nb\n>c", "|a\nb\nc") { |editor| 2.times { editor.select_lines } }
    assert_edit("<a\nb\nc>", "|a\nb\nc") { |editor| 5.times { editor.select_lines } }
  end

  def test_deletes_words_and_line_ends
    assert_edit("one | three", "one two| three") { |editor| editor.delete_to(:word_left) }
    assert_edit("one|two", "one| two") { |editor| editor.delete_to(:word_right) }
    assert_edit("a\n|c", "a\nb|c") { |editor| editor.delete_to(:line_start) }
    assert_edit("a|c", "a\n|c") { |editor| editor.delete_to(:line_start) }
    assert_edit("a|\nc", "a|b\nc") { |editor| editor.delete_to(:line_end) }
    assert_edit("a|c", "a|\nc") { |editor| editor.delete_to(:line_end) }
    assert_edit("a|d", "a<bc>d") { |editor| editor.delete_to(:word_left) }
  end

  def test_goes_to_the_matching_bracket
    ruby = Canopus::Language.for_path("a.rb")
    go = lambda do |editor|
      document, deadline = editor.language_document, Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      until document.request(rows: [0], syntax: true).syntax_ready? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        document.poll
        sleep 0.005
      end
      editor.go_to_bracket
    end
    assert_edit("f([1|], 2)", "f(|[1], 2)", language: ruby, &go)
    assert_edit("f(|[1], 2)", "f([1]|, 2)", language: ruby, &go)
    assert_edit("f([1], 2|)", "f([1], |2)", language: ruby, &go)
    assert_edit("x| = 1", "x| = 1", language: ruby, &go)
  end

  def test_cursor_keeps_its_place_when_a_line_changes
    assert_edit("# fo|o\nx", "fo|o\nx", &:toggle_comment)
    assert_edit("fo|o\nx", "# fo|o\nx", &:toggle_comment)
    assert_edit("    fo|o", "fo|o", &:indent)
    assert_edit("日|本", "  日|本") { |editor| editor.indent(outdent: true) }
  end

  def test_read_only_text_stays
    buffer = Canopus::Buffer.new("b\na\n", read_only: true)
    editor = Canopus::Editor.new(buffer)
    %i[delete_lines join_lines sort_lines].each { |command| assert_raises(Canopus::Error) { editor.public_send(command) } }
    assert_equal "b\na\n", buffer.text
  ensure
    editor&.dispose
  end
end
