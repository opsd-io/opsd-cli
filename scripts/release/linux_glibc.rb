# frozen_string_literal: true

require "open3"
require "pathname"

# Read version requirements, not strings from debug information or symbols
# defined by a library. Include native Ruby extensions and relocated libraries.
module LinuxGlibc
  module_function

  def required_versions(output)
    needs = false
    output.lines.filter_map do |line|
      needs = line.start_with?("Version needs section") if line.start_with?("Version ")
      line[/\bName: GLIBC_(\d+(?:\.\d+)+)\s/, 1] if needs
    end
  end

  def minimum(runtime)
    files = runtime.glob("**/*", File::FNM_DOTMATCH).select do |file|
      !file.symlink? && file.file? && file.binread(4) == "\x7fELF"
    end
    raise "Missing Linux Ruby executable" unless files.include?(runtime.join("bin/ruby").realpath)

    versions = files.flat_map do |file|
      output, error, status = Open3.capture3({ "LC_ALL" => "C" }, "readelf", "--wide", "--version-info", file.to_s)
      raise "Cannot inspect #{file}: #{error}" unless status.success?

      required_versions(output)
    end
    versions.max_by { |version| version.split(".").map(&:to_i) } || raise("Missing GLIBC requirements in #{runtime}")
  end
end

if $PROGRAM_NAME == __FILE__
  puts LinuxGlibc.minimum(Pathname(ARGV.fetch(0)).realpath)
end
