# frozen_string_literal: true

ENV["MT_NO_PLUGINS"] = "1"
gem "minitest", "~> 6.0"
require "minitest/autorun"
require "minitest/mock"
$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "canopus"

# Open documents share two analysis processes. Holding them between tests saves starting them again for each test.
module AnalysisProcesses
  Scheduler = Canopus::Language.const_get(:BackgroundAnalysis, false)::Scheduler

  def self.hold = @scheduler = Scheduler.acquire
  def self.release = Scheduler.release(@scheduler)
end
AnalysisProcesses.hold
Minitest.after_run { AnalysisProcesses.release }
