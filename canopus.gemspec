# frozen_string_literal: true

require_relative "lib/canopus/version"

Gem::Specification.new do |spec|
  spec.name = "canopus"
  spec.version = Canopus::VERSION
  spec.authors = ["Yudai Takada"]
  spec.email = ["t.yudai92@gmail.com"]
  spec.summary = "A pure Ruby text editor with persistent buffers and language tools"
  spec.homepage = "https://github.com/noxdea/canopus"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"
  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "allowed_push_host" => "https://rubygems.org",
    "rubygems_mfa_required" => "true"
  }
  spec.files = Dir.chdir(__dir__) { Dir["{lib,sig,exe,assets,docs,examples,tools}/**/*", "README.md", "CHANGELOG.md", "LICENSE.txt"].select { |path| File.file?(path) } }
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}).map { |path| File.basename(path) }
  spec.require_paths = ["lib"]
  spec.add_dependency "alhena", ">= 0.2", "< 0.4"
  spec.add_dependency "alkaid", "~> 0.1.2"
  spec.add_dependency "antares", ">= 0.2.1", "< 0.4.0"
  spec.add_dependency "denebola", ">= 0.2.1", "< 0.5.0"
  spec.add_dependency "editorconfig", "~> 0.2.2"
  spec.add_dependency "gienah", "~> 0.1.2"
  spec.add_dependency "kochab", "~> 0.2.0"
  spec.add_dependency "megrez", "~> 0.1.1"
  spec.add_dependency "menkar", "~> 0.1.2"
  spec.add_dependency "porrima", ">= 0.2", "< 0.4"
  spec.add_dependency "prism", ">= 1", "< 3"
  spec.add_dependency "rexml", ">= 3.2", "< 4"
  spec.add_dependency "rouge", "~> 5.0"
  spec.add_dependency "sadr", "~> 0.2.0"
  spec.add_dependency "saiph", "~> 0.1.3"
  spec.add_dependency "spica", ">= 0.2.2", "< 0.3"
  spec.add_dependency "tarazed", "~> 0.2.9"
  spec.add_dependency "thuban", "~> 0.6.0"
  spec.add_dependency "timeout", ">= 0.3", "< 1"
  spec.add_dependency "unicode-display_width", "~> 3.2"
  spec.add_dependency "xamidimura", "~> 0.1.0"
  spec.add_dependency "zaniah", ">= 0.6", "< 0.13"
end
