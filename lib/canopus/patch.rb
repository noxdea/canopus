# frozen_string_literal: true

module Canopus
  class Patch
    Edit = Data.define(:old_range, :new_range, :old_text, :new_text)
    attr_reader :edits, :before, :after
    def initialize(before, after, changes)
      @before, @after = before, after
      delta = 0
      @edits = changes.each_with_index.sort_by do |((range, _), index)|
        [range.begin, range.end + (range.exclude_end? ? 0 : 1), index]
      end.map do |((range, text), _)|
        ending = range.end + (range.exclude_end? ? 0 : 1)
        old = range.begin...ending
        start = range.begin + delta
        delta += text.bytesize - (ending - range.begin)
        Edit.new(old, start...(start + text.bytesize), before.byteslice(old).to_s.freeze, text.dup.freeze)
      end.freeze
    end
    def map_offset(offset, bias: :right)
      index = @edits.bsearch_index { |edit| edit.old_range.begin > offset } || @edits.length
      return offset if index.zero?
      edit = @edits[index - 1]
      return offset + edit.new_range.end - edit.old_range.end if edit.old_range.end < offset
      return edit.new_range.end if bias == :right
      @edits.bsearch { |candidate| candidate.old_range.end >= offset }.new_range.begin
    end
    def inverse = Patch.new(after, before, edits.map { |e| [e.new_range, e.old_text] })
    def compose(other) = Composite.new([self, other])
  end
end

require_relative "patch/composite"
require_relative "patch/reload"
