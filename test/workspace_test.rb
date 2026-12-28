# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"
require "stringio"
require "canopus/cli"

class WorkspaceTest < Minitest::Test
  def setup
    @directory = Dir.mktmpdir("canopus-workspace-")
    @workspace = Canopus::Workspace.new(root: @directory)
    @window = Zaniah::Platform.open_window(width: 640, height: 260)
    @controller = Canopus::Controller.new(@workspace, @window)
  end
  def teardown
    @workspace.close
    @window.on_close { true }
    @window.close
    FileUtils.remove_entry(@directory)
  end
  def key(value) = @controller.input(Zaniah::Input::KeyDown.new(value, false))
  def type(value) = @controller.input(Zaniah::Input::TextInput.new(value))

  def test_keymap_context_uses_current_vim_mode
    @controller.keymap.bind("f8", "pane.split_right", context: "Editor && vim_mode == normal")
    key("f8")
    assert_equal 1, @workspace.panes.length
    @workspace.settings.merge!("vim_mode" => true)
    key("f8")
    assert_equal 2, @workspace.panes.length
    type("i")
    assert_equal :insert, @workspace.vim.mode
    key("f8")
    assert_equal 2, @workspace.panes.length
    key("escape")
    key("f8")
    assert_equal 3, @workspace.panes.length
  end

  def test_new_documents_use_current_text_settings
    @workspace.settings.merge!("tab_size" => 2, "soft_wrap" => true)
    editor = @workspace.new_buffer
    assert_equal 2, editor.tab_size
    assert_equal 2, editor.display_map.tab_map.tab_size
    assert_equal 100, editor.display_map.wrap_map.width
    @workspace.call("view.wrap")
    assert_nil editor.display_map.wrap_map.width
  end

  def test_multicursor_and_line_movement_shortcuts_reach_editor_actions
    type("one one\ntwo")
    @workspace.editor.select(0, 3)
    key("cmd-shift-l")
    assert_equal [0...3, 4...7], @workspace.editor.selections.map(&:range)
    key("alt-shift-down")
    assert_equal "two\none one", @workspace.editor.buffer.text
    assert_equal [4...7, 8...11], @workspace.editor.selections.map(&:range)
    key("cmd-z")
    assert_equal "one one\ntwo", @workspace.editor.buffer.text
  end

  def test_line_shortcuts_reach_editor_actions_outside_vim_mode
    text = -> { @workspace.editor.buffer.text }
    @workspace.new_buffer.insert_text("one two\n  three\nfour", auto_indent: false, pair: false)
    @workspace.editor.select(0)
    {"ctrl-enter" => "one two\n\n  three\nfour", "ctrl-shift-k" => "one two\n  three\nfour", "ctrl-shift-enter" => "one two\n  \n  three\nfour",
      "alt-backspace" => "one two\n\n  three\nfour", "cmd-shift-k" => "one two\n  three\nfour", "ctrl-delete" => "one two\nthree\nfour",
      "cmd-delete" => "one two\n\nfour", "cmd-backspace" => "one two\nfour", "ctrl-j" => "one two four"}.each do |stroke, expected|
      key(stroke)
      assert_equal expected, text.call, stroke
    end
    key("cmd-l")
    assert_equal 0...12, @workspace.editor.primary.range
    @workspace.call("edit.title_case")
    assert_equal "One Two Four", text.call
    @workspace.settings.merge!("vim_mode" => true)
    %w[ctrl-shift-k ctrl-j ctrl-enter].each { |stroke| key(stroke) }
    assert_equal "One Two Four", text.call
  end

  def test_settings_keymap_replaces_old_bindings_and_updates_palette_labels
    @workspace.settings.merge!("keymap" => [{"bindings" => {"f8 f9" => "pane.split_right", "f12" => "file.new"}}])
    key("f8")
    assert_equal 1, @workspace.panes.length
    key("f9")
    assert_equal 2, @workspace.panes.length
    labels = @controller.view.send(:shortcut_labels)
    assert_equal "f8  f9", labels["pane.split_right"]
    assert_equal "f12", labels["file.new"]
    refute labels.key?("language.definition")
    @workspace.settings.merge!("keymap" => [{"context" => "Editor && vim_mode == normal", "bindings" => {"f8" => "pane.split_right"}}])
    key("f8")
    assert_equal 2, @workspace.panes.length
    @workspace.settings.merge!("vim_mode" => true)
    key("f8")
    assert_equal 3, @workspace.panes.length
    key("f9")
    assert_equal 3, @workspace.panes.length
  end

  def test_language_keymap_changes_with_the_active_document
    @workspace.settings.merge!("keymap" => [{"bindings" => {"f8" => "pane.split_right"}}],
      "languages" => {"ruby" => {"keymap" => [{"bindings" => {"f8" => "file.new"}}]}})
    ruby_editor = @workspace.open("new.rb")
    key("f8")
    refute_same ruby_editor, @workspace.editor
    assert_equal 1, @workspace.panes.length
    key("f8")
    assert_equal 2, @workspace.panes.length
  end

  def test_user_chord_overrides_default_single_key_without_stale_palette_hint
    @workspace.settings.merge!("keymap" => [{"bindings" => {"ctrl-k ctrl-s" => "pane.split_right"}}])
    requests = []
    @workspace.stub(:language_request, ->(kind, **) { requests << kind }) do
      key("ctrl-k")
      assert_empty requests
      assert_equal 1, @workspace.panes.length
      refute_equal "ctrl-k", @controller.view.send(:shortcut_labels)["language.hover"]
      key("ctrl-s")
      assert_equal 2, @workspace.panes.length
    end
  end

  def test_save_as_applies_the_new_language_settings_in_all_panes
    @workspace.settings.merge!("languages" => {"ruby" => {"tab_size" => 2, "use_tabs" => true, "soft_wrap" => true}})
    @workspace.split
    @workspace.save_buffer(path: "new.rb")
    @workspace.panes.each do |pane|
      assert_equal 2, pane.active.tab_size
      assert pane.active.use_tabs
      assert_equal 100, pane.active.display_map.wrap_map.width
    end
  end

  def test_png_export_settles_visible_language_results_before_final_paint
    File.write(File.join(@directory, "export.rb"), "class Example\nend\n")
    editor = @workspace.open("export.rb")
    @window.text_system = Zaniah::TextSystem::Renderer.new
    Canopus::CLI.send(:settle_export, @controller, @window, timeout: 5)
    document = editor.language_document
    refute document.pending?
    assert document.tokens_current?(0)
    assert document.tokens_for(0).any? { |name, _| name.start_with?("Keyword") }
    cached = @controller.view.instance_variable_get(:@code_caches).fetch(editor).values
    assert cached.any? { |value| value.first.equal?(document.tokens_for(0)) }
  end

  def test_png_export_times_out_instead_of_saving_unfinished_background_state
    @workspace.editor.language_document.stub(:pending?, true) do
      error = assert_raises(Canopus::Error) { Canopus::CLI.send(:settle_export, @controller, @window, timeout: 0) }
      assert_includes error.message, "PNG export timed out"
    end
  end

  def test_png_export_rejects_failed_background_work
    failure = RuntimeError.new("syntax worker failed")
    @workspace.editor.language_document.stub(:analysis_error, failure) do
      error = assert_raises(Canopus::Error) { Canopus::CLI.send(:settle_export, @controller, @window) }
      assert_equal "PNG export failed: syntax worker failed", error.message
    end
    @workspace.editor.display_map.stub(:layout_error, failure) do
      assert_raises(Canopus::Error) { Canopus::CLI.send(:settle_export, @controller, @window) }
    end
  end

  def test_diagnostics_are_collected_once_and_reused_until_invalidated
    type("first\nsecond\nthird")
    @workspace.split
    calls = []
    @workspace.stub(:diagnostics_for, ->(buffer) { calls << buffer; [] }) do
      @controller.tick
      assert_equal [@workspace.editor.buffer], calls
      @window.request_frame
      @controller.tick
      assert_equal [@workspace.editor.buffer], calls
      @workspace.invalidate_diagnostics(@workspace.editor.buffer)
      @window.request_frame
      @controller.tick
      assert_equal [@workspace.editor.buffer] * 2, calls
    end
  end

  def test_typing_selection_clipboard_history_and_keyup
    type("日本 hello")
    key("cmd-a")
    key("cmd-c")
    key("right")
    key("cmd-v")
    assert_equal "日本 hello日本 hello", @workspace.editor.buffer.text
    key("cmd-z")
    assert_equal "日本 hello", @workspace.editor.buffer.text
    @controller.input(Zaniah::Input::KeyUp.new("cmd-z"))
    assert_equal "日本 hello", @workspace.editor.buffer.text
    key("cmd-shift-z")
    assert_equal "日本 hello日本 hello", @workspace.editor.buffer.text
  end

  def test_find_scrolls_and_repeats_in_both_directions
    type((1..100).map { |number| "line #{number}" }.join("\n"))
    editor = @workspace.editor
    editor.select(0).reveal_cursor
    key("f3")
    assert_equal :search, @workspace.palette[:kind]
    type("LINE [579]0")
    %w[ctrl-alt-r ctrl-alt-c enter].each { |stroke| key(stroke) }
    rows = lambda do |stroke|
      key(stroke)
      row = editor.buffer.rope.point_at(editor.primary.start).row
      assert_includes editor.scroll_y..(editor.scroll_y + editor.viewport_rows), row
      [row + 1, @workspace.message]
    end
    assert_equal 49, editor.buffer.rope.point_at(editor.primary.head).row
    assert_operator editor.scroll_y, :>, 0
    assert_equal [70, "2 of 3 matches"], rows.call("f3")
    assert_equal [90, "3 of 3 matches"], rows.call("cmd-g")
    assert_equal [50, "1 of 3 matches"], rows.call("f3")
    assert_equal [90, "3 of 3 matches"], rows.call("shift-f3")
    editor.select(editor.buffer.rope.line_start(60))
    assert_equal [50, "1 of 3 matches"], rows.call("cmd-shift-g")
    @workspace.new_buffer
    key("f3")
    assert_equal "0 matches", @workspace.message
  end

  def test_go_to_line_clamps_and_rejects_other_text
    type("first\n日本語\nlast")
    {"2" => 6, "2:3" => 12, " 2 : 99 " => 15, "0" => 0, "99" => 16}.each do |query, offset|
      key("ctrl-g")
      type(query)
      key("enter")
      assert_equal offset, @workspace.editor.primary.head, query
    end
    key("ctrl-g")
    type("two")
    key("enter")
    assert_match(/Enter a line number/, @workspace.message)
    assert_equal 16, @workspace.editor.primary.head
  end

  def test_copy_and_cut_use_whole_lines_without_a_selection
    type("one\ntwo\nthree")
    editor = @workspace.editor
    editor.select(5)
    key("cmd-c")
    key("cmd-v")
    assert_equal ["one\ntwo\ntwo\nthree", 9], [editor.buffer.text, editor.primary.head]
    key("cmd-z")
    assert_equal ["one\ntwo\nthree", 5], [editor.buffer.text, editor.primary.head]
    editor.select(10)
    key("cmd-x")
    assert_equal "one\ntwo\n", editor.buffer.text
    editor.select(0, 3)
    key("cmd-v")
    assert_equal "three\n\ntwo\n", editor.buffer.text
  end

  def test_paste_gives_each_cursor_its_own_copy_and_keeps_line_endings
    path = File.join(@directory, "crlf.txt")
    File.binwrite(path, "a b\r\nc d\r\n")
    editor = @workspace.open(path)
    editor.select(0, 1).select(5, 6, add: true)
    key("cmd-c")
    editor.select(3).select(8, add: true)
    key("cmd-v")
    assert_equal "a ba\r\nc dc\r\n", editor.buffer.text
    editor.select(0)
    key("cmd-v")
    assert_equal "a\r\nca ba\r\nc dc\r\n", editor.buffer.text
    @window.singleton_class.attr_accessor :clipboard
    @window.clipboard = "x\ny\rz\r\n"
    editor.select(0)
    key("cmd-v")
    assert_equal "x\r\ny\r\nz\r\na\r\nca ba\r\nc dc\r\n", editor.buffer.text
  end

  def test_split_shares_buffer_and_transforms_other_cursor
    type("hello")
    first = @workspace.editor
    @workspace.split
    second = @workspace.editor
    assert_same first.buffer, second.buffer
    second.select(0)
    type("big ")
    assert_equal 9, first.primary.head
    key("cmd-z")
    assert_equal "hello", first.buffer.text
    assert_equal 5, first.primary.head
  end

  def test_palette_opens_files_and_executes_commands
    File.binwrite(File.join(@directory, "hello.rb"), "puts :hello\n")
    key("cmd-p")
    type("hlrb")
    assert_equal ["hello.rb"], @workspace.palette[:matches]
    key("enter")
    assert_equal "puts :hello\n", @workspace.editor.buffer.text
    key("cmd-shift-p")
    type("pane.split_down")
    key("enter")
    assert_equal 2, @workspace.panes.length
  end

  def test_file_finder_keeps_recent_files_first_when_scores_tie
    File.write(File.join(@directory, "a.rb"), "")
    File.write(File.join(@directory, "long_recent_file.rb"), "")
    @workspace.open("long_recent_file.rb")
    @workspace.palette_open(:files)
    assert_equal ["long_recent_file.rb", "a.rb"], @workspace.palette[:matches]
  end

  def test_palettes_match_words_in_any_order
    FileUtils.mkdir_p(File.join(@directory, "app/models"))
    File.write(File.join(@directory, "app/models/user.rb"), "")
    @workspace.open("app/models/user.rb")
    @workspace.palette_open(:files)
    type("user mod")
    assert_equal ["app/models/user.rb"], @workspace.palette[:matches]
    @workspace.palette_open(:commands)
    type("panel output")
    refute_empty @workspace.palette[:matches]
    assert @workspace.palette[:matches].all? { |title| title.match?(/output/i) || title.match?(/panel/i) }
  end

  def test_workspace_symbol_shortcut_and_action_accept_a_query
    assert_equal({"cmd-t" => "", "ctrl-t" => ""},
      Canopus::Command::DEFAULT_KEYBINDINGS.fetch("language.workspace_symbols"))
    key("cmd-t")
    assert_equal :workspace_symbols, @workspace.palette[:kind]
    type("Example")
    requests = []
    @workspace.stub(:language_request, ->(kind, **options) { requests << [kind, options] }) { @workspace.palette_accept }
    assert_equal [[:workspace_symbols, {query: "Example"}]], requests
  end

  def test_session_draft_conflicts_and_shared_buffers
    path, session = File.join(@directory, "hello.rb"), File.join(@directory, "session.json")
    File.binwrite(path, "old\n")
    original = @workspace.open(path)
    original.insert_text("new ")
    @workspace.split
    @workspace.active_pane.pin
    @workspace.save_session(session)
    File.binwrite(path, "externally modified\n")
    @workspace.restore_session(session)
    restored = @workspace.editor
    assert restored.buffer.dirty?
    assert_equal "new old\n", restored.buffer.text
    assert_includes @workspace.active_pane.pinned, restored
    assert_same restored.buffer, @workspace.panes.first.editors.last.buffer
    assert_raises(Canopus::SaveConflict) { restored.buffer.save }
    assert_equal "externally modified\n", File.read(path)
  end

  def test_session_survives_files_that_changed_or_became_unreadable
    paths = %w[short.txt binary.txt found.txt].to_h { |name| [name, File.join(@directory, name)] }
    paths.each_value { |path| File.binwrite(path, "needle one\nneedle two\n") }
    @workspace.search_project("needle", async: false)
    paths.each_value { |path| @workspace.open(path).select(18) }
    draft = @workspace.new_buffer
    draft.insert_text("unsaved work")
    session = File.join(@directory, "session.json")
    @workspace.save_session(session)
    File.binwrite(paths["short.txt"], "日")
    File.binwrite(paths["binary.txt"], "\0\1\2\3".b * 64)
    @workspace.restore_session(session)
    editors = @workspace.active_pane.editors.to_h { |current| [current.buffer.path && File.basename(current.buffer.path), current] }
    assert_equal 3, editors.fetch("short.txt").primary.head
    assert_equal 18, editors.fetch("found.txt").primary.head
    assert_equal "unsaved work", editors.fetch(nil).buffer.text
    refute editors.key?("binary.txt")
    refute @workspace.active_pane.editors.any? { |current| current.buffer.is_a?(Canopus::MultiBuffer) }
    assert_equal "Session restored without binary.txt, search results", @workspace.message
  end

  def test_invalid_session_does_not_destroy_current_workspace
    type("keep this draft")
    original = @workspace.editor
    path = File.join(@directory, "bad.json")
    File.write(path, JSON.generate(version: 1, panes: [{tabs: []}], layout: {pane: 999}))
    assert_raises(IndexError) { @workspace.restore_session(path) }
    assert_same original, @workspace.editor
    type("!")
    assert_equal "keep this draft!", original.buffer.text
  end

  def test_save_as_reuses_the_buffer_and_rejects_an_open_destination
    original = @workspace.editor
    type("draft")
    @workspace.save_buffer(path: "saved.rb")
    assert_same original.buffer, @workspace.open("saved.rb").buffer
    assert_equal "ruby", original.language_document.definition.name
    assert_equal [original.buffer], @workspace.buffers.values
    another = @workspace.new_buffer
    another.insert_text("keep")
    assert_raises(Canopus::Error) { @workspace.save_buffer(path: "saved.rb") }
    assert_equal "draft", File.read(File.join(@directory, "saved.rb"))
    assert_equal "keep", another.buffer.text
    @workspace.settings.merge!("vim_mode" => true)
    @workspace.vim.feed(":")
    "w vim.rb".each_char { |char| @workspace.vim.feed(char) }
    @workspace.vim.feed("enter")
    assert_same another.buffer, @workspace.open("vim.rb").buffer
  end

  def test_session_preserves_selections_and_background_drafts
    type("日本 hello")
    original = @workspace.editor
    original.select(0, 6)
    original.select(7, 12, add: true)
    hidden = Canopus::Buffer.new("background", draft: true)
    @workspace.buffers[hidden.object_id] = hidden
    session = File.join(@directory, "session.json")
    @workspace.save_session(session)
    @workspace.restore_session(session)
    assert_equal [[0, 6], [7, 12]], @workspace.editor.selections.map { |selection| [selection.anchor, selection.head] }
    assert_includes @workspace.buffers.values.map(&:text), "background"
    data = JSON.parse(File.read(session))
    data["panes"] << data["panes"].first
    data["layout"] = {"direction" => "horizontal", "children" => [{"pane" => 0}, {"pane" => 0}]}
    File.write(session, JSON.generate(data))
    current = @workspace.editor
    assert_raises(Canopus::Error) { @workspace.restore_session(session) }
    assert_same current, @workspace.editor
  end

  def test_opening_a_directory_is_an_error
    error = assert_raises(Canopus::Error) { @workspace.open(@directory) }
    assert_match(/is a directory/, error.message)
    assert_equal 1, @workspace.buffers.length
  end

  def test_file_aliases_share_a_buffer_and_disconnected_lsp_does_not_prevent_close
    path = File.join(@directory, "real.rb")
    File.write(path, "original")
    File.symlink(path, File.join(@directory, "alias.rb"))
    original = @workspace.open(path)
    assert_same original.buffer, @workspace.open("alias.rb").buffer
    client = Object.new
    client.define_singleton_method(:close) { |_| raise IOError, "closed pipe" }
    @workspace.instance_variable_set(:@opened_lsp_documents, {[client, original.buffer] => true})
    @workspace.close_editor(original)
    refute_includes @workspace.buffers.values, original.buffer
    assert_empty @workspace.instance_variable_get(:@opened_lsp_documents)
    assert_match(/closed pipe/, @workspace.message)
  rescue NotImplementedError, Errno::EACCES
    skip "symlinks unavailable"
  end

  def test_rename_cannot_hide_an_unsaved_destination_and_saves_notify_lsp
    path = File.join(@directory, "old.rb")
    File.write(path, "old")
    original = @workspace.open(path)
    draft = @workspace.open("new.rb")
    draft.insert_text("precious draft")
    assert_raises(Canopus::Error) { @workspace.rename_project_entry("old.rb", "new.rb") }
    assert File.file?(path)
    assert_includes @workspace.buffers.values, draft.buffer
    assert_equal "precious draft", draft.buffer.text
    notifications = []
    client = Object.new
    client.define_singleton_method(:save) { |uri| notifications << uri }
    client.define_singleton_method(:close) { |_| }
    @workspace.instance_variable_set(:@opened_lsp_documents, {[client, original.buffer] => true})
    original.insert_text("saved ")
    @workspace.save_buffer(original.buffer)
    assert_equal [Sadr::Protocol.uri(File.realpath(path))], notifications
  end

  def test_new_path_cannot_overwrite_an_existing_file
    path = File.join(@directory, "created_elsewhere.rb")
    buffer = Canopus::Buffer.new("new", path: path)
    File.write(path, "precious")
    assert_raises(Canopus::SaveConflict) { buffer.save }
    assert_equal "precious", File.read(path)
  end
  def test_discarded_last_tab_does_not_remain_as_an_unsaved_hidden_buffer
    path = File.join(@directory, "discard.txt")
    File.write(path, "disk")
    current = @workspace.open(path)
    current.insert_text("unsaved")
    @workspace.close_editor(current, discard: true)
    refute @workspace.buffers.values.any?(&:dirty?)
    assert_equal "disk", @workspace.open(path).buffer.text
  end

  def test_settings_merge_is_validated_and_comments_survive
    settings = Canopus::Settings.new({"languages" => {"ruby" => {"tab_size" => 2}}})
    assert_equal 2, settings.for_language("ruby")["tab_size"]
    assert_raises(Canopus::Error) { settings.merge!("tab_size" => 0) }
    assert_equal 4, settings["tab_size"]
    path = File.join(@directory, "settings.jsonc")
    File.write(path, "{ // keep this\n  \"tab_size\": 4,\n}\n")
    settings.set_file(path, "tab_size", 2)
    assert_includes File.read(path), "// keep this"
    assert_equal 2, Canopus::Settings.new(path)["tab_size"]
  end

  def test_ui_layout_mouse_and_virtualization
    type((1..1000).map { |number| "line #{number}" }.join("\n"))
    @workspace.editor.select(0)
    @workspace.editor.scroll(dy: -2000)
    @controller.tick
    assert_operator @controller.view.row_layouts.length, :<, 30
    assert @controller.view.accessibility.any? { |node| node[:role] == :textbox }
    box = @controller.view.editor_bounds.fetch(@workspace.editor)
    point = Zaniah::Point.new(box.x + 70, box.y + 10)
    @controller.input(Zaniah::Input::MouseDown.new(point, :left, [], 1))
    assert_operator @workspace.editor.primary.head, :>, 0
    assert_operator @workspace.editor.primary.head, :<, 10
  end

  def test_multiple_clicks_select_the_word_or_line_under_the_pointer
    type("bar foo baz\nlast line")
    @controller.tick
    box = @controller.view.editor_bounds.fetch(@workspace.editor)
    click = lambda do |offset, count|
      @controller.view.stub(:offset_at, offset) do
        (1..count).each { |number| @controller.input(Zaniah::Input::MouseDown.new(Zaniah::Point.new(box.x + 70, box.y + 10), :left, [], number)) }
      end
      @workspace.editor.primary.range
    end
    [4, 5, 7].each { |offset| assert_equal 4...7, click.call(offset, 2) }
    assert_equal 0...12, click.call(5, 3)
    assert_equal 12...21, click.call(16, 3)
  end

  def test_unknown_vim_command_is_reported
    @workspace.settings.merge!("vim_mode" => true)
    [":", *"frobnicate".chars].each { |character| type(character) }
    key("enter")
    assert_equal "Not an editor command: frobnicate", @workspace.message
  end

  def test_close_requires_explicit_discard_and_vim_routes_text_once
    @workspace.settings.merge!("vim_mode" => true)
    key("i")
    type("i")
    type("abc")
    key("esc")
    key("x")
    type("x")
    assert_equal "ab", @workspace.editor.buffer.text
    assert_equal false, @window.close
    assert_equal :confirm_close, @workspace.palette[:kind]
    key("down")
    key("enter")
    assert @window.closed?
  end

  def test_tui_fragmented_utf8_arrow_and_paste
    tui = Zaniah::Platform.open_window(backend: :tui, output: StringIO.new)
    events = []
    tui.on_input { |event| events << event }
    "日".b.bytes.each { |byte| tui.feed_input(byte.chr) }
    tui.feed_input("\e[")
    tui.feed_input("D")
    tui.feed_input("\e[200~a\nb")
    tui.feed_input("\e[201~")
    assert_equal ["日", "left", "a\nb"], events.map { |event| event.respond_to?(:text) ? event.text : event.keystroke }
    tui.close
  end

  def test_cli_help_and_invalid_dimensions_do_not_open_windows
    output, error = StringIO.new, StringIO.new
    assert_equal 0, Canopus::CLI.main(["--help"], output: output, error: error)
    assert_includes output.string, "--headless"
    assert_equal 1, Canopus::CLI.main(["--size", "1x1"], output: output, error: error)
    assert_includes error.string, "dimensions"
  end
end
