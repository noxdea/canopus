# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class ProjectReplaceTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir("canopus-project-replace-")
    File.binwrite(File.join(@root, "a.rb"), "old_name(1)\r\n日本 old_name\r\n")
    File.binwrite(File.join(@root, "b.rb"), "x\nold_name OLD_NAME old_names\n")
    File.binwrite(File.join(@root, "c.rb"), "other\n")
    @workspace = Canopus::Workspace.new(root: @root)
    @window = Zaniah::Platform.open_window(width: 640, height: 260)
    @controller = Canopus::Controller.new(@workspace, @window)
  end

  def teardown
    @workspace.close
    @window.on_close { true }
    @window.close
    FileUtils.remove_entry(@root)
  end

  def type(find, replacement, *options)
    @controller.key("ctrl-shift-h")
    options.each { |key| @controller.key(key) }
    @controller.input_text(find)
    @controller.key("enter")
    @controller.input_text(replacement) unless replacement.empty?
    @controller.key("enter")
    @workspace.instance_variable_get(:@search_job).join(5)
    @workspace.drain
  end

  def disk(name) = File.binread(File.join(@root, name)).force_encoding(Encoding::UTF_8)

  def test_replacements_wait_for_save_and_one_undo_restores_every_file
    type("old_name", "new_name", "ctrl-alt-w")
    result = @workspace.editor.buffer
    assert_equal "3 replacements in 2 files (unsaved) — review, then Save to save source files", @workspace.message
    assert_equal %w[a.rb b.rb], result.excerpts.map { |excerpt| File.basename(excerpt.buffer.path) }.uniq
    assert_equal "x\nold_name OLD_NAME old_names\n", disk("b.rb")
    @controller.key("ctrl-z")
    assert(result.excerpts.none? { |excerpt| excerpt.buffer.text.include?("new_name") })
    @controller.key("ctrl-shift-z")
    @controller.key("ctrl-s")
    assert_equal "new_name(1)\r\n日本 new_name\r\n", disk("a.rb")
    assert_equal "x\nnew_name OLD_NAME old_names\n", disk("b.rb")
    assert_equal "other\n", disk("c.rb")
  end

  def test_regular_expression_captures_and_unsaved_drafts
    draft = @workspace.open("c.rb").buffer
    draft.edit([[0...0, "old_draft "]])
    type("old_(\\w+)", "\\1_new", "ctrl-alt-r")
    assert_equal "draft_new other\n", draft.text
    assert_equal "other\n", disk("c.rb")
    assert_includes @workspace.editor.buffer.text, "names_new"
  end

  def test_empty_replacement_deletes_matches_and_a_later_search_does_not_replace
    type("old_name", "")
    assert_includes @workspace.editor.buffer.text, "日本 \r\n"
    @workspace.search_project("other", async: false)
    assert_includes @workspace.editor.buffer.text, "other"
    assert_match(/\A1 matches/, @workspace.message)
  end

  def test_invalid_patterns_and_references_change_nothing
    @workspace.call("search.replace_project")
    @controller.key("ctrl-alt-r")
    @controller.input(Zaniah::Input::TextInput.new("("))
    @controller.input(Zaniah::Input::KeyDown.new("enter", false))
    refute_empty @workspace.message
    assert_nil @workspace.palette
    type("old_name", "\\k<missing", "ctrl-alt-r")
    assert_match(/invalid group name/, @workspace.message)
    assert @workspace.buffers.values.none?(&:dirty?)
  end

  def test_another_result_tab_follows_the_replacement_with_one_update
    other = @workspace.search_project("old_name", async: false)
    updates = 0
    subscription = other.on_edit { updates += 1 }
    type("old_name", "new_name")
    assert_equal @workspace.editor.buffer.text, other.text
    assert_includes other.text, "new_name"
    @workspace.editor.undo
    assert_equal @workspace.editor.buffer.text, other.text
    refute_includes other.text, "new_name"
    @workspace.editor.redo
    assert_equal @workspace.editor.buffer.text, other.text
    assert_equal 3, updates
  ensure
    subscription&.detach
  end
end
