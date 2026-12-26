# frozen_string_literal: true

module Canopus
  module Plugins
    # What a sandboxed process may use to run other programs: those installed on
    # the system, without the settings and data of the user.
    module Programs
      PREFIXES = ["/usr", "/usr/local", "/opt/homebrew"].freeze
      DIRECTORIES = (["/bin", "/sbin", "/Library/Developer", "/etc/gitconfig"] +
        PREFIXES.product(%w[bin sbin lib lib64 libexec share opt Cellar etc/gitconfig]).map { |parts| parts.join("/") }).freeze
      # Without HOME, since Git and others stop at settings that exist but cannot be read.
      ENVIRONMENT = %w[PATH LANG LC_ALL TMPDIR].freeze

      module_function

      # Programs that the user installed below the home directory are in PATH, in a directory such as ~/.cargo/bin.
      def paths
        own = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR)
          .select { |path| File.absolute_path(path) == path && File.basename(path).match?(/\A(?:s?bin|shims)\z/) }
        (DIRECTORIES + own).uniq.select { |path| File.exist?(path) }
      end
    end
  end
end
