# frozen_string_literal: true

require_relative "workspace/view"

module Canopus
  class Controller
    attr_reader :workspace, :view, :window, :keymap
    def initialize(workspace, window)
      @workspace, @window, @view = workspace, window, Workspace::View.new(workspace)
      workspace.window = window
      workspace.register_action("terminal.copy", condition: "Terminal || TaskOutput") { terminal_copy }
      workspace.register_action("terminal.paste", condition: "Terminal || TaskOutput") do
        terminal_paste(@window.respond_to?(:clipboard) ? @window.clipboard.to_s : @clipboard)
      end
      workspace.register_action("terminal.command.previous", description: "Go to Previous Terminal Command", condition: "Terminal") do
        @view.terminal_command(:previous)
      end
      workspace.register_action("terminal.command.next", description: "Go to Next Terminal Command", condition: "Terminal") do
        @view.terminal_command(:next)
      end
      workspace.register_action("terminal.command.toggle_fold", description: "Toggle Terminal Command Output", condition: "Terminal") do
        @view.terminal_toggle_command
      end
      reload_keymap
      window.draw { workspace.drain; @view }
      window.on_input { |event| input(event) }
      window.on_close { close_requested }
      window.on_appearance { |_| workspace.apply_settings if workspace.settings["theme"] == "auto" } if window.respond_to?(:on_appearance)
      window.on_tick do
        workspace.drain_terminals
        workspace.drain_task_outputs
        workspace.drain
        workspace.poll_changes
        workspace.poll_settings
        workspace.poll_auto_save
        workspace.poll_recovery
        reload_keymap
        workspace.poll_git_changes
        poll_display_maps
        poll_language_documents
        poll_scroll
        window.request_frame if @view.tick
        window.close if wait_complete?
      end
      @clipboard, @terminal_focus = "", nil
      workspace.new_buffer unless workspace.editor
    end
    def wait_for(paths)
      @wait_paths = paths.map { |path| @workspace.canonical_path(path) }.uniq
    end
    def input(event)
      return if focused_ui_widget? &&
        [Zaniah::Input::KeyDown, Zaniah::Input::TextInput, Zaniah::Input::Composition].any? { |type| event.is_a?(type) }

      case event
      when Zaniah::Input::KeyUp, Zaniah::Input::MouseDown, Zaniah::Input::FileDrop
        @suppress_key_text = false
      when Zaniah::Input::Composition
        unless @workspace.palette
          @composing = !event.text.empty?
          @suppress_key_text = false if @composing
        end
      when Zaniah::Input::TextInput
        @composing = false
        suppressed, @suppress_key_text = @suppress_key_text, false
        return if suppressed
      end
      cancel_scroll if event.is_a?(Zaniah::Input::KeyDown) || event.is_a?(Zaniah::Input::TextInput) || event.is_a?(Zaniah::Input::MouseDown)
      @view.reset_blink unless event.is_a?(Zaniah::Input::MouseMove)
      return if palette_input(event)
      case event
      when Zaniah::Input::FileDrop
        event.paths.each { |path| @workspace.open(path) if File.file?(path) }
      when Zaniah::Input::TextInput
        input_text(event.text)
      when Zaniah::Input::Composition
        if focused_terminal
          @workspace.terminal_composition = event
        else
          @workspace.new_buffer unless @workspace.editor
          @workspace.editor.composition = event
        end
      when Zaniah::Input::KeyDown
        key(event.keystroke)
      when Zaniah::Input::MouseDown
        mouse_down(event)
      when Zaniah::Input::MouseMove
        mouse_move(event) if @drag
        if @minimap_drag
          pane, editor = @minimap_drag
          @view.minimap_scroll(editor, event.position) if @workspace.panes.include?(pane) && pane.editors.include?(editor)
        end
        resize_drag(event.position) if @resize_drag
        scroll_drag(event.position) if @scroll_drag
        if @terminal_drag
          @terminal_drag == :selection ? @view.terminal_select(event.position, extend: true) : terminal_mouse(event, :move)
        elsif !(@drag || @resize_drag || @scroll_drag || @drag_file || @drag_tab)
          hit = @view.hit(event.position)
          target = hit&.first
          terminal = if target == :terminal
            hit[1] if @workspace.terminal_visible
          elsif target == :terminal_command
            hit[2] if @workspace.terminal_visible
          elsif target == :task_output
            @workspace.task_terminal if @workspace.task_output_visible
          end
          @view.focus_terminal(terminal) if terminal
          terminal_mouse(event, :move, terminal: terminal) if terminal&.vt&.modes&.[](1003)
        end
        unless @drag || @resize_drag || @scroll_drag || @minimap_drag || @drag_file || @drag_tab || @terminal_drag
          target = @view.hit(event.position)
          if target&.first == :editor
            current = target.last
            @workspace.debug_hover(current, @view.offset_at(current, event.position))
          else
            @workspace.debug_hover(nil, nil)
          end
        end
      when Zaniah::Input::MouseUp
        @workspace.flush_terminal_resize if @resize_drag
        @resize_drag = nil
        @scroll_drag = nil
        @minimap_drag = nil
        if @drag_file
          path, origin = @drag_file
          target = @view.hit(event.position)
          if target&.first == :directory && (event.position.x - origin.x).abs + (event.position.y - origin.y).abs > 10
            @workspace.rename_project_entry(path, File.join(target[1], File.basename(path)))
          end
          @drag_file = nil
        end
        terminal_mouse(event, :release) if @terminal_drag && @terminal_drag != :selection
        if @terminal_drag == :selection && @workspace.settings["terminal"]["copy_on_select"]
          @clipboard = @view.terminal_selected_text
          @window.clipboard = @clipboard if @window.respond_to?(:clipboard=)
        end
        @terminal_drag = nil
        if @drag_tab
          from, editor, origin = @drag_tab
          if (event.position.x - origin.x).abs + (event.position.y - origin.y).abs > 10
            target = @view.hit(event.position)
            if target && [:editor, :tab, :pane].include?(target.first)
              @workspace.move_tab(from: from, to: target[1], editor: editor, index: target.first == :tab ? target[1].editors.index(target[2]) : nil)
            end
          end
          @drag_tab = nil
        end
        if @drag_terminal_tab
          from, origin = @drag_terminal_tab
          target = @view.hit(event.position)
          if target&.first == :terminal_tab && (event.position.x - origin.x).abs + (event.position.y - origin.y).abs > 10
            @workspace.move_terminal(from, target[1])
          end
          @drag_terminal_tab = nil
        end
        @drag = nil
      when Zaniah::Input::ScrollWheel
        scroll(event)
      end
      @window.request_frame
    rescue StandardError => error
      @workspace.message = error.message
      @window.request_frame
    end
    def input_text(text)
      if @workspace.palette
        return if [:workspace_edit, :confirm_close, :confirm_tab_close, :confirm_terminal_close, :confirm_terminal_paste, :trash_file, :recovery,
          :breakpoint_actions].include?(@workspace.palette[:kind])
        @workspace.palette[:query].clear if @workspace.palette.delete(:seeded)
        @workspace.palette[:query] << text
        @workspace.update_palette
      elsif (terminal = focused_terminal)
        @workspace.terminal_composition = nil
        terminal.write(text)
      else
        @workspace.new_buffer unless @workspace.editor
        if @workspace.settings["vim_mode"]
          text.each_grapheme_cluster { |character| @workspace.vim.feed(character) }
        else
          @workspace.editor.composition = nil
          @workspace.editor.insert_text(text)
        end
      end
    end
    def key(stroke)
      @suppress_key_text = false
      reload_keymap
      stroke = Zaniah::Input::Keystroke.normalize(stroke)
      return palette_key(stroke) if @workspace.palette
      return if @composing && (stroke.split("-") & %w[ctrl cmd]).empty?
      if stroke == "cmd-q" || stroke == "ctrl-q" && !focused_terminal
        return @window.close
      end
      if (terminal = focused_terminal)
        if terminal_focused? && stroke == "enter" && terminal.respond_to?(:alive?) && !terminal.alive?
          return @workspace.restart_terminal
        end
        mode = @workspace.settings["vim_mode"] && @workspace.editor ? @workspace.vim.mode.to_s : false
        context = @workspace.command_context(terminal: terminal_focused?,
          task_output: @terminal_focus == :task_output).merge("Editor" => false, "vim_mode" => mode)
        action = @keymap.dispatch(stroke, context: context)
        if action && action != :pending
          @drag_terminal_tab = nil if action == "terminal.close"
          return @workspace.call(action, context: context)
        elsif action == :pending
          return
        elsif ["cmd-c", "ctrl-shift-c"].include?(stroke)
          return terminal_copy
        end
        parts = stroke.split("-")
        name = parts.pop
        return if (name.length == 1 || name == "space") && (parts & %w[ctrl alt cmd]).empty?
        name = {"esc" => "escape", "pageup" => "page_up", "pagedown" => "page_down", "space" => " "}.fetch(name, name)
        return terminal.key(name, control: parts.include?("ctrl"), alt: parts.include?("alt"), shift: parts.include?("shift"))
      end
      return @workspace.settings_completions if stroke == "ctrl-space" && @workspace.editor && @workspace.settings_document?(@workspace.editor.buffer)
      mode = @workspace.settings["vim_mode"] && @workspace.editor ? @workspace.vim.mode.to_s : false
      context = @workspace.command_context.merge("vim_mode" => mode)
      action = @keymap.dispatch(stroke, context: context)
      if action
        # Native adapters deliver text separately after printable key down.
        # Cocoa also sends an empty Composition before that ordinary commit.
        @suppress_key_text = stroke.match?(/\A(?:(?:alt|shift)-)*(?:space|[^\x00-\x1f\x7f])\z/)
        @drag_tab = nil if action.to_s.start_with?("tab.close") || action == "pane.close"
        return action == :pending ? nil : @workspace.call(action, context: context)
      end
      if ["cmd-c", "ctrl-c", "cmd-x", "ctrl-x", "cmd-v", "ctrl-v"].include?(stroke) && !(@workspace.settings["vim_mode"] && stroke == "ctrl-v")
        return clipboard(stroke.split("-").last)
      end
      if ["tab", "shift-tab"].include?(stroke) && @workspace.editor&.snippet_active?
        stroke == "tab" ? @workspace.editor.next_snippet : @workspace.editor.previous_snippet
        return @workspace.show_snippet_choices
      end
      parts = stroke.split("-")
      name = parts.pop
      @workspace.new_buffer unless @workspace.editor
      if @workspace.settings["vim_mode"]
        @workspace.vim.feed(stroke) if name.length > 1 || parts.include?("ctrl")
        return
      end
      editor = @workspace.editor
      shift = parts.include?("shift")
      movement = {"left" => :left, "right" => :right, "up" => :up, "down" => :down,
        "home" => :line_start, "end" => :line_end, "pageup" => :page_up, "pagedown" => :page_down}[name]
      if movement
        movement = {left: :word_left, right: :word_right}.fetch(movement, movement) if parts.include?("alt") || parts.include?("ctrl")
        movement = {left: :line_start, right: :line_end, up: :file_start, down: :file_end}.fetch(movement, movement) if parts.include?("cmd")
        editor.move(movement, extend: shift)
      else
        case name
        when "backspace" then editor.delete_backward
        when "delete" then editor.delete_forward
        when "enter" then editor.insert_text("\n")
        when "tab" then shift ? editor.indent(outdent: true) : (editor.next_snippet || editor.insert_text(editor.use_tabs ? "\t" : " " * editor.tab_size))
        when "esc" then @workspace.dismiss_hover; editor.clear_snippet; editor.composition = nil; editor.select(editor.primary.head)
        end
      end
    end
    def tick
      reload_keymap
      @window.tick
    end
    def cancel_scroll = @scroll_motion = nil
    def poll_language_documents
      visible = @workspace.panes.filter_map(&:active)
      @language_viewports ||= {}
      @language_viewports.delete_if { |editor, _| !visible.include?(editor) }
      inactive = @workspace.panes.flat_map(&:editors).uniq - visible
      @language_poll_index = (@language_poll_index || -1) + 1
      candidates = visible + (inactive.empty? ? [] : [inactive[@language_poll_index % inactive.length]])
      candidates.each do |editor|
        document = editor.language_document
        sticky = false
        if visible.include?(editor)
          @workspace.request_document_highlights(editor)
          @workspace.request_document_links(editor)
          map = editor.display_map
          first = editor.scroll_y.floor.clamp(0, map.row_count - 1)
          last = [first + editor.viewport_rows, first + 255, map.row_count - 1].min
          sticky = @workspace.sticky_scroll_enabled?(editor)
          symbols = sticky || @workspace.breadcrumbs_enabled?(editor)
          cached = @language_viewports[editor]
          # The persistent display tree changes on edits, folds, blocks and
          # completed wrap batches. Idle polls need not walk every visible row.
          unless cached && cached[0].equal?(document) && cached[1].equal?(map.tree) &&
              cached[2] == editor.buffer.version && cached[3] == first && cached[4] == last && cached[7] == symbols
            rows = (first..last).map { |row| map.source_row(row) }.uniq.sort
            document.request(rows: rows, syntax: symbols)
            inlay_ranges = @workspace.visible_inlay_hint_ranges(editor, first...(last + 1))
            lens_ranges = @workspace.visible_code_lens_ranges(editor, first...(last + 1))
            cached = @language_viewports[editor] = [document, map.tree, editor.buffer.version, first, last, inlay_ranges, lens_ranges, symbols]
          end
          cached[5].each do |rows|
            @workspace.request_inlay_hints(editor, rows, start: true)
          end
          cached[6].each do |rows|
            @workspace.request_code_lenses(editor, rows, start: true)
          end
          @workspace.request_sticky_symbols(editor) if symbols
        end
        changed = document.poll
        @workspace.refresh_sticky_fallback(editor, document) if visible.include?(editor) && symbols && document.syntax_ready?
        @workspace.invalidate_brackets(editor.buffer) if changed
        @workspace.language_ready(editor, document)
        @window.request_frame if changed
      rescue StandardError => error
        @workspace.message = "Language analysis: #{error.message}"
      end
    end
    def poll_scroll(now: Process.clock_gettime(Process::CLOCK_MONOTONIC))
      return false unless @scroll_motion
      editor, vx, vy, time = @scroll_motion
      friction = @workspace.settings["scroll_friction"]
      if @workspace.palette || friction.zero? || !@workspace.panes.any? { |pane| pane.active.equal?(editor) }
        cancel_scroll
        return false
      end
      elapsed = now - time
      return false unless elapsed.positive?
      # Exact exponential integration makes motion independent of frame rate.
      decay = Math.exp(-friction * elapsed)
      x, y = editor.scroll_x, editor.scroll_y
      editor.scroll(dx: vx * (1 - decay) / friction, dy: vy * (1 - decay) / friction)
      vx = editor.scroll_x == x ? 0 : vx * decay
      vy = editor.scroll_y == y ? 0 : vy * decay
      @scroll_motion = vx.abs < 0.2 && vy.abs < 0.01 ? nil : [editor, vx, vy, now]
      changed = editor.scroll_x != x || editor.scroll_y != y
      @window.request_frame if changed
      changed
    end
    def poll_display_maps
      visible = @workspace.panes.filter_map(&:active)
      inactive = @workspace.panes.flat_map(&:editors) - visible
      targets = visible.map { |editor| [editor, [224 / [visible.length, 1].max, 1].max] }
      unless inactive.empty?
        @layout_poll_index = ((@layout_poll_index || -1) + 1) % inactive.length
        targets << [inactive[@layout_poll_index], 32]
      end
      targets.each do |editor, limit|
        map = editor.display_map
        next unless map.pending?
        top = editor.scroll_y
        first = top.floor.clamp(0, map.row_count - 1)
        anchor = map.to_buffer(DisplayPoint.new(first, 0))
        cursor_was_visible = map.to_display(editor.primary.head).row.between?(first, first + editor.viewport_rows - 1)
        next unless map.poll(max_lines: limit)
        editor.scroll(dy: map.to_display(anchor).row + top % 1 - editor.scroll_y)
        editor.reveal_cursor if @workspace.editor.equal?(editor) && cursor_was_visible
        @window.request_frame
      rescue StandardError => error
        @workspace.message = "Background layout failed: #{error.message}"
      end
    end
    def close_requested
      if @discard_close || @workspace.buffers.values.none?(&:dirty?)
        @workspace.palette = nil
        return true
      end
      @workspace.palette = {kind: :confirm_close, query: "Save changes before closing?", index: 0, matches: ["Save all", "Discard changes", "Cancel"]}
      @window.request_frame
      false
    end

    private
    def wait_complete?
      return false unless @wait_paths
      return false if @wait_paths.any? do |path|
        @workspace.panes.any? { |pane| pane.editors.any? { |editor| editor.buffer.path == path } }
      end
      @wait_paths = nil
      true
    end

    def focused_ui_widget? = !@window.dispatcher.focused.nil?

    def reload_keymap
      language = @workspace.editor&.language_document&.definition&.name
      groups = @workspace.settings["languages"].dig(language, "keymap") || @workspace.settings["keymap"]
      return if @keymap_groups.equal?(groups) && @command_version == @workspace.commands.version
      unless @keymap_groups == groups && @command_version == @workspace.commands.version
        replacement = Zaniah::Input::Keymap.new
        @workspace.commands.each do |definition|
          bindings = definition.keybinding.is_a?(String) ? {definition.keybinding => ""} : definition.keybinding || {}
          bindings.each do |keys, binding_context|
            condition = [definition.when, binding_context].reject(&:empty?).map { |value| "(#{value})" }.join(" && ")
            replacement.bind(keys, definition.id, context: condition)
          end
        end
        groups.each do |group|
          group.fetch("bindings").each { |keys, action| replacement.bind(keys, action, context: group.fetch("context")) }
        end
        @keymap = replacement
        @view.keymap = replacement
      end
      @keymap_groups = groups
      @command_version = @workspace.commands.version
    end
    def palette_input(event)
      return false unless @workspace.palette
      @drag = @resize_drag = @scroll_drag = @minimap_drag = @terminal_drag = @drag_file = @drag_tab = @drag_terminal_tab = nil
      case event
      when Zaniah::Input::KeyDown then key(event.keystroke)
      when Zaniah::Input::TextInput then input_text(event.text)
      when Zaniah::Input::MouseDown then mouse_down(event)
      end
      @window.request_frame
      true
    end
    def clipboard(operation)
      editor = @workspace.editor
      return paste(editor, (@window.respond_to?(:clipboard) ? @window.clipboard : @clipboard).to_s) if operation == "v"
      # Without a selection, copy and cut act on whole lines.
      lines = editor.selections.all?(&:empty?)
      ranges = lines ? editor.selections.map { |selection| editor.line_range(selection.head) }.uniq : editor.selections.map(&:range)
      parts = ranges.map { |range| editor.buffer.rope.byteslice(range).to_s }
      parts.map! { |part| part.sub(/(?:\r\n|[\r\n\u2028\u2029])\z/, "") } if lines
      @copied = {parts: parts, lines: lines, value: lines ? parts.map { |part| part + editor.buffer.line_ending }.join : parts.join("\n")}
      @clipboard = @copied[:value]
      @window.clipboard = @clipboard if @window.respond_to?(:clipboard=)
      return unless operation == "x"
      lines ? editor.edit(ranges.map { |range| [range, ""] }, kind: :cut) : editor.replace_selections("", kind: :cut)
    end
    def paste(editor, value)
      convert = ->(text) { text.gsub(/\r\n?|\n/) { editor.buffer.line_ending } }
      value = convert.call(value)
      copied = @copied if @copied && convert.call(@copied[:value]) == value
      if copied && copied[:parts].length > 1 && copied[:parts].length == editor.selections.length
        editor.replace_selections(copied[:parts].map(&convert), kind: :paste)
      elsif copied&.fetch(:lines) && editor.selections.length == 1 && editor.primary.empty?
        before, head = editor.selections, editor.primary.head
        editor.select(editor.line_range(head).begin)
        editor.replace_selections(value, kind: :paste, before_selections: before)
        editor.select(head + value.bytesize)
      else
        editor.insert_text(value, auto_indent: false, pair: false)
      end
      editor.reveal_cursor
    end
    def palette_key(stroke)
      palette = @workspace.palette
      if palette[:search_options] && (option = {"ctrl-alt-r" => :regexp, "ctrl-alt-c" => :case_sensitive, "ctrl-alt-w" => :whole_word, "ctrl-alt-s" => :selection_only}[stroke])
        return if option == :selection_only && palette[:kind].start_with?("project_")
        palette[:search_options][option] = !palette[:search_options][option]
        @workspace.update_palette
        return
      end
      case stroke
      when "tab", "shift-tab"
        if palette[:kind] == :snippet_choices
          @workspace.palette_accept
          stroke == "tab" ? @workspace.editor.next_snippet : @workspace.editor.previous_snippet
          @workspace.show_snippet_choices
        end
      when "esc"
        @workspace.palette = nil
      when "up" then palette[:index] = [palette[:index] - 1, 0].max
      when "down" then palette[:index] = [palette[:index] + 1, [palette[:matches].length - 1, 0].max].min
      when "pageup", "pagedown"
        if palette[:kind] == :workspace_edit
          step = palette.fetch(:detail_rows, 8)
          maximum = [palette.fetch(:detail_lines, []).length - step, 0].max
          palette[:details_scroll] = (palette.fetch(:details_scroll, 0) + (stroke == "pageup" ? -step : step)).clamp(0, maximum)
        end
      when "backspace"
        return if [:workspace_edit, :confirm_close, :confirm_tab_close, :confirm_terminal_close, :confirm_terminal_paste, :trash_file, :recovery,
          :breakpoint_actions].include?(palette[:kind])
        palette[:query] = palette.delete(:seeded) ? +"" : palette[:query].grapheme_clusters[0...-1].join
        @workspace.update_palette
      when "enter"
        if palette[:kind] == :workspace_edit
          result = if palette[:index].zero?
            begin
              @workspace.apply_workspace_edit(palette[:edit], confirmed: true)
            rescue StandardError => error
              {"applied" => false, "failureReason" => error.message}
            end
          else
            {"applied" => false, "failureReason" => "User cancelled"}
          end
          palette[:response]&.fulfill(result.slice("applied", "failureReason", "failedChange"))
          @workspace.palette = nil if @workspace.palette.equal?(palette)
          if result["applied"]
            palette[:on_applied]&.call
          elsif result["failureReason"] != "User cancelled"
            @workspace.message = result["failureReason"].to_s
          end
        elsif palette[:kind] == :recovery
          @workspace.resolve_recovery(palette[:index].zero? ? :restore : :discard)
        elsif palette[:kind] == :confirm_close
          case palette[:index]
          when 0
            dirty = @workspace.buffers.values.flat_map { |buffer| buffer.is_a?(MultiBuffer) ? buffer.excerpts.map(&:buffer) : [buffer] }.uniq.select(&:dirty?)
            raise Error, "Save untitled documents first, then close again" if dirty.any? { |buffer| !buffer.path }
            dirty.each { |buffer| @workspace.save_buffer(buffer) }
            @workspace.palette = nil
            @window.close
          when 1 then @discard_close = true; @window.close
          else @workspace.palette = nil
          end
        elsif palette[:kind] == :confirm_tab_close
          @workspace.resolve_tab_close([:save, :discard, :cancel].fetch(palette[:index]))
        elsif palette[:kind] == :confirm_terminal_close
          index = @workspace.terminals.index(palette[:terminal])
          @workspace.palette = nil
          @workspace.close_terminal(index) if palette[:index].zero? && index
        elsif palette[:kind] == :confirm_terminal_paste
          value = palette[:text]
          terminal = palette[:terminal]
          @workspace.palette = nil
          terminal&.paste(value) if palette[:index].zero?
        elsif palette[:kind] == :terminal_rename
          @workspace.rename_terminal(palette[:query])
          @workspace.palette = nil
        elsif palette[:kind] == :terminal_commands
          command = @workspace.palette_accept
          @workspace.message = "Command output is no longer in scrollback" if command && !@view.terminal_command_jump(command)
        else
          @workspace.palette_accept
        end
      end
    end
    def mouse_down(event)
      action = @view.hit(event.position)
      return unless action
      @window.dispatcher.focus(nil)
      kind, *args = action
      return if @workspace.palette && (kind != :palette || event.button != :left)
      if [:file, :directory].include?(kind)
        @workspace.selected_project_path = args.first
        @drag_file = [args.first, event.position] if event.button == :left
        if event.button == :right
          @workspace.palette_open(:commands, command_ids: %w[project.new_file project.new_folder project.rename project.trash],
            context: @workspace.command_context)
          return
        end
      end
      @terminal_focus = if [:terminal, :terminal_command, :terminal_tab, :terminal_close].include?(kind)
        :terminal
      elsif [:task_output, :task_output_tab, :task_output_close].include?(kind)
        :task_output
      end
      if kind == :terminal || kind == :terminal_command
        current = kind == :terminal ? args.first : args[1]
        if current && (index = @workspace.terminals.index(current))
          @workspace.activate_terminal(index)
          @view.focus_terminal(current)
        end
      elsif kind == :task_output && args.first
        @view.focus_terminal(args.first)
      end
      case kind
      when :decoration, :context_decoration
        if event.button == :left
          args[0].call(args[1], args[2])
        elsif event.button == :right && args[0].respond_to?(:right_click)
          args[0].right_click(args[1], args[2])
        end
      when :git_hunk then @workspace.toggle_git_hunk(args[0], row: args[1]) if event.button == :left
      when :hover_link
        return unless event.button == :left
        uri = URI.parse(args.first)
        @window.open_url(uri.to_s) if %w[http https].include?(uri.scheme) && uri.host && @window.respond_to?(:open_url)
      when :dismiss_notification then @workspace.dismiss_notification(args.first)
      when :buffer_format then @workspace.show_encoding_actions(args.first) if event.button == :left
      when :pane then @workspace.focus(args.first)
      when :split_resize, :dock_resize then @resize_drag = action
      when :scrollbar
        editor, direction, track, thumb, maximum = args
        coordinate = direction == :vertical ? event.position.y : event.position.x
        start = direction == :vertical ? thumb.y : thumb.x
        length = direction == :vertical ? thumb.height : thumb.width
        grab = coordinate.between?(start, start + length) ? coordinate - start : length / 2.0
        @scroll_drag = [editor, direction, track, thumb, maximum, grab]
        scroll_drag(event.position)
      when :minimap
        pane, editor = args
        if event.button == :left && pane.active.equal?(editor) && @view.minimap_scroll(editor, event.position)
          @workspace.focus(pane)
          @minimap_drag = [pane, editor]
        end
      when :terminal, :task_output
        return if event.button == :left && @view.terminal_open_link(event.position, modifiers: event.modifiers)
        tracking = [1000, 1002, 1003].any? { |mode| focused_terminal.vt.modes[mode] }
        if tracking && !event.modifiers.map(&:to_s).include?("shift")
          @terminal_drag = event.button
          terminal_mouse(event, :press)
        else
          @terminal_drag = :selection
          @view.terminal_select(event.position)
        end
      when :terminal_command
        @view.terminal_toggle_command(args.first) if event.button == :left
      when :terminal_tab
        @workspace.activate_terminal(args.first)
        @drag_terminal_tab = [args.first, event.position] if event.button == :left
      when :terminal_close
        @workspace.request_terminal_close(args.first) if event.button == :left
      when :task_output_tab
        @workspace.activate_task_output(args.first)
      when :task_output_close
        output = @workspace.task_outputs[args.first]
        if event.button == :left && output
          @workspace.task_runner.running?(output) ? @workspace.stop_task(output) : @workspace.close_task_output(args.first)
        end
      when :file then @workspace.open(args.first)
      when :directory then @workspace.project_tree.toggle(args.first)
      when :tab
        pane, editor = args
        if event.button == :middle && @workspace.settings["tabs"]["close_on_middle_click"]
          @workspace.request_close([editor])
        elsif event.button == :left
          @workspace.activate_tab(pane, editor)
          @drag_tab = [pane, editor, event.position]
        end
      when :tab_close
        @workspace.request_close([args.last]) if event.button == :left
      when :editor
        pane, editor = args
        @workspace.focus(pane)
        position = @view.offset_at(editor, event.position)
        modifiers = event.modifiers.map(&:to_s)
        anchor = modifiers.include?("shift") ? editor.primary.anchor : position
        if anchor == position && event.click_count > 1
          range = event.click_count == 2 ? editor.word_range(position) : editor.line_range(position)
          editor.select(range.begin, range.end, add: modifiers.include?("alt"))
        else
          editor.select(anchor, position, add: modifiers.include?("alt"))
        end
        rectangle = modifiers.include?("alt") && event.click_count == 1
        @drag = [editor, rectangle ? anchor : editor.primary.anchor, event.position, rectangle]
      when :sticky
        pane, editor, offset, version, generation = args
        if event.button == :left && editor.buffer.version == version &&
            @workspace.document_symbol_generation(editor) == generation && pane.editors.include?(editor)
          @workspace.activate_tab(pane, editor)
          editor.select(offset)
          editor.reveal_cursor
        end
      when :breadcrumb
        pane, editor, item, context = args
        @workspace.show_breadcrumb_menu(pane, editor, item, context) if event.button == :left
      when :palette
        @workspace.palette[:index] = args.first
        palette_key("enter")
      end
    end
    def mouse_move(event)
      editor, anchor, _origin, rectangle = @drag
      offset = @view.offset_at(editor, event.position)
      rectangle ? editor.rectangle(editor.display_map.to_display(anchor), editor.display_map.to_display(offset)) : editor.select(anchor, offset)
    end
    def scroll(event)
      cancel_scroll
      raise ArgumentError, "scroll deltas must be finite" unless [event.delta.x, event.delta.y].all? { |value| value.is_a?(Numeric) && value.finite? }
      action = @view.hit(event.position)
      if [:editor, :scrollbar, :sticky, :breadcrumb, :minimap].include?(action&.first)
        editor = case action.first
        when :editor then action.last
        when :sticky, :breadcrumb then action[2]
        when :minimap then action[2]
        else action[1]
        end
        editor.scroll(dx: event.delta.x, dy: event.delta.y / 20.0)
        # Cocoa already supplies native momentum deltas (numeric NSEvent phase).
        # Other backends get a bounded decaying tail; zero friction disables it.
        if !event.phase.is_a?(Numeric) && @workspace.settings["scroll_friction"].positive?
          @scroll_motion = [editor, event.delta.x * 10, event.delta.y / 2.0, Process.clock_gettime(Process::CLOCK_MONOTONIC)]
        end
      elsif [:file, :directory].include?(action&.first)
        @view.project_scroll(event.delta.y / 24.0)
      elsif [:terminal, :terminal_command, :task_output].include?(action&.first)
        terminal = action.first == :terminal_command ? action[2] : action[1]
        terminal ||= action.first == :task_output ? @workspace.task_terminal : @workspace.terminal
        @view.focus_terminal(terminal)
        if [1000, 1002, 1003].any? { |mode| terminal.vt.modes[mode] }
          if (position = @view.terminal_point(event.position))
            terminal.mouse(button: event.delta.y.positive? ? :wheel_down : :wheel_up, column: position[0], row: position[1])
          end
        else
          @view.terminal_scroll(event.delta.y / 20.0)
        end
      end
    end
    def scroll_drag(point)
      editor, direction, track, thumb, maximum, grab = @scroll_drag
      if direction == :vertical
        fraction = (point.y - track.y - grab) / [track.height - thumb.height, 1].max
        editor.scroll(dy: fraction.clamp(0, 1) * maximum - editor.scroll_y)
      else
        fraction = (point.x - track.x - grab) / [track.width - thumb.width, 1].max
        editor.scroll(dx: fraction.clamp(0, 1) * maximum - editor.scroll_x)
      end
    end
    def terminal_mouse(event, action, terminal: focused_terminal)
      return unless terminal
      position = @view.terminal_point(event.position)
      return unless position
      column, row = position
      modifiers = event.modifiers.map(&:to_s)
      terminal.mouse(button: @terminal_drag, column: column, row: row, action: action,
        shift: modifiers.include?("shift"), alt: modifiers.include?("alt"), control: modifiers.include?("ctrl"))
    end

    def terminal_paste(text)
      if @workspace.settings["terminal"]["confirm_multiline_paste"] && text.match?(/[\r\n].*[\r\n]?/m)
        @workspace.palette = {kind: :confirm_terminal_paste, query: "Paste multiple lines into the terminal?", index: 1,
          matches: ["Paste", "Cancel"], text: text, terminal: focused_terminal}
      else
        focused_terminal&.paste(text)
      end
    end
    def terminal_copy
      @clipboard = @view.terminal_selected_text
      @window.clipboard = @clipboard if @window.respond_to?(:clipboard=)
    end
    def focused_terminal
      return @workspace.terminal if terminal_focused? && @workspace.terminal_visible
      return @workspace.task_terminal if @terminal_focus == :task_output && @workspace.task_output_visible
      nil
    end
    def terminal_focused? = @terminal_focus == :terminal || @terminal_focus == true
    def resize_drag(point)
      kind, target, bounds = @resize_drag
      if kind == :split_resize
        value = target[:direction] == :horizontal ? (point.x - bounds.x).to_f / bounds.width : (point.y - bounds.y).to_f / bounds.height
        target[:ratio] = value.clamp(0.1, 0.9)
      else
        size = case target
        when :left then point.x - bounds.x
        when :right then bounds.right - point.x
        when :bottom then bounds.bottom - 26 - point.y
        end
        @workspace.panels.resize(target, size.clamp(80, target == :bottom ? bounds.height * 0.7 : bounds.width * 0.4))
      end
    end
  end
end
