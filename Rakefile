# frozen_string_literal: true

require "etc"
require "rake/testtask"
require "bundler/gem_tasks"

# Half of the processors run a share of the test files each; the others stay free for the processes that tests start
# and wait for. TEST=path runs one file alone.
shares = ENV["TEST"] ? 1 : [Etc.nprocessors / 2, 1].max
test_shares = Dir["test/**/*_test.rb"].sort.group_by.with_index { |_, index| index % shares }.map do |number, files|
  Rake::TestTask.new("test:#{number}") do |test|
    test.description = nil
    test.libs << "lib" << "test"
    test.test_files = files
  end.name
end

desc "Run tests"
multitask test: test_shares

desc "Measure performance (BUDGET=1 enables assertions)"
task :bench do
  Dir["bench/*.rb"].sort.each { |path| ruby "--yjit", path }
end

task default: :test

desc "Regenerate deterministic demo media"
task :demo do
  Dir["demo/*.rb"].sort.each { |path| ruby "-Ilib", path }
end
