# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class SearchPreviewTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir("canopus-search-preview-")
    @workspace = Canopus::Workspace.new(root: @root)
    @controller = Canopus::Controller.new(@workspace, Zaniah::Platform.open_window)
    @workspace.editor.insert_text("日本 cat\nCAT dog\ncat")
    @workspace.editor.select(0, 0)
  end

  def teardown
    @workspace.close
    FileUtils.remove_entry(@root)
  end

  def highlighted(rows = 0...3)
    @workspace.decorations.items_for(@workspace.editor.buffer, rows).select { |item| item.source == :search_match }.map(&:range)
  end

  def test_matches_follow_the_query_and_options_until_the_prompt_closes
    @workspace.call("search.buffer")
    @controller.input_text("cat")
    assert_equal ["2 matches", [7...10, 19...22]], [@workspace.palette[:status], highlighted]
    assert_equal [19...22], highlighted(2...3)
    @controller.key("ctrl-alt-c")
    assert_equal ["3 matches", 3], [@workspace.palette[:status], highlighted.length]
    @controller.input_text("x")
    assert_equal ["0 matches", []], [@workspace.palette[:status], highlighted]
    @controller.key("backspace")
    assert_equal 3, highlighted.length
    @controller.key("esc")
    assert_empty highlighted
    assert_equal 0, @workspace.editor.primary.head
  end

  def test_unfinished_patterns_report_an_error_and_empty_matches_are_not_highlighted
    @workspace.call("search.buffer")
    @controller.key("ctrl-alt-r")
    @controller.input_text("(")
    refute_nil @workspace.palette[:status]
    assert_empty highlighted
    @controller.key("backspace")
    @controller.input_text("x*")
    assert_empty highlighted
  end

  def test_selected_text_starts_the_query_and_typing_replaces_it
    @workspace.editor.select(7, 10)
    @workspace.call("search.buffer")
    assert_equal ["cat", 2], [@workspace.palette[:query], highlighted.length]
    @controller.input_text("do")
    @controller.input_text("g")
    assert_equal ["dog", [15...18]], [@workspace.palette[:query], highlighted]
    @controller.key("esc")
    @workspace.editor.select(7, 14)
    @workspace.call("search.buffer")
    assert_empty @workspace.palette[:query]
  end

  def test_replacement_prompt_keeps_the_matches_visible
    @workspace.call("search.replace")
    @controller.input_text("cat")
    @controller.key("enter")
    assert_equal :replace_value, @workspace.palette[:kind]
    assert_equal 2, highlighted.length
    @controller.input_text("cow")
    @controller.key("enter")
    assert_empty highlighted
    assert_equal "日本 cow\nCAT dog\ncow", @workspace.editor.buffer.text
  end
end
