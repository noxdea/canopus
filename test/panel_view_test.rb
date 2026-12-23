# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class PanelViewTest < Minitest::Test
  def test_tree_panels_draw_their_rows_in_place_accept_clicks_and_settle
    Dir.mktmpdir do |root|
      path = File.join(root, "app.rb")
      File.binwrite(path, "one\ntwo\n")
      workspace = Canopus::Workspace.new(root: root)
      window = Zaniah::Platform.open_window(width: 900, height: 900)
      window.text_system = Zaniah::TextSystem::Renderer.new
      window.device.define_singleton_method(:render) { |*, **| }
      Canopus::Controller.new(workspace, window)
      workspace.breakpoints.add(path, 2)
      workspace.panels.show("debug")
      3.times { window.request_frame; window.tick }

      x, y, = window.text_runs.find { |run| run[2] == "app.rb:2" }
      assert x, "breakpoint row was not drawn"
      transforms = window.scene.sprite_batches.each_index.flat_map do |index|
        first, count = window.scene.expand_sprite_batch(index)
        Array.new(count) { |offset| window.scene.sprite_transform(first + offset * Zaniah::Scene::SPRITE_STRIDE) }
      end
      assert_equal [Zaniah::Transform.identity], transforms.uniq
      refute window.animation_active?

      window.input(Zaniah::Input::MouseDown.new(Zaniah::Point.new(x + 4, y + 4), :left, [], 1))
      assert_equal File.realpath(path), workspace.editor.buffer.path
      assert_equal 4, workspace.editor.primary.head
    ensure
      workspace&.close
      window&.close
    end
  end
end
