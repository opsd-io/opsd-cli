# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "coverage/release"

root = File.realpath("../..", __dir__)
version = File.read(File.join(root, ".ruby-version")).strip
abort "Run with MRI Ruby #{version}" unless RUBY_ENGINE == "ruby" && RUBY_VERSION == version
output = File.join(root, ".tmp/cli-coverage")
FileUtils.mkdir_p(output)
FileUtils.rm_f(%w[summary.md coverage.json].map { |file| File.join(output, file) })

Dir.mktmpdir("opsd-coverage") do |dir|
  files = CliCoverage.baseline(root)
  env = {
    "OPSD_COVERAGE_DIR" => dir, "OPSD_COVERAGE_ROOT" => root,
    "RUBYLIB" => [File.join(__dir__, "coverage"), ENV["RUBYLIB"]].compact.join(File::PATH_SEPARATOR),
    "RUBYOPT" => ["-ropsd_coverage_probe", ENV["RUBYOPT"]].compact.join(" ")
  }
  passed = system(env, "sh", "scripts/ci/run_unit_cli_tests.sh", chdir: root)
  status = $?.exitstatus || 1

  snapshots = Dir.glob(File.join(dir, "*.json"))
  # A late preload still captures lazy imports, masking an unmeasured CLI boot.
  boots = snapshots.count do |file|
    snapshot = JSON.parse(File.read(file))
    CliCoverage.merge!(files, snapshot)
    snapshot.key?("lib/opsd/cli.rb")
  end
  abort "Missing CLI subprocess coverage" if boots < 2

  summary = CliCoverage.summarize(files)
  report = { "ruby" => RUBY_VERSION, "suite" => "cli-unit", "passed" => passed,
             "processes" => snapshots.size, "files" => summary, "totals" => CliCoverage.totals(summary) }
  if ENV["GITHUB_ACTIONS"] == "true"
    report["source"] = CliCoverage::Release.source(ENV).merge("date" => Time.now.utc.strftime("%F"))
  end
  File.write(File.join(output, "coverage.json"), JSON.pretty_generate(report) + "\n")
  File.write(File.join(output, "summary.md"), CliCoverage.markdown(report))
  report["totals"].each { |kind, counts| puts "#{kind}: #{CliCoverage.metric(counts)}" }
  exit status
end
