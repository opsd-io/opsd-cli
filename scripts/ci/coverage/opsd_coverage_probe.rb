# frozen_string_literal: true

require_relative "report"

# RUBYOPT loads this before Minitest registers its own at_exit hook, including
# in the Ruby interpreters started by bin/opsd and bin/opsd-mcp.
directory = ENV.fetch("OPSD_COVERAGE_DIR")
root = ENV.fetch("OPSD_COVERAGE_ROOT")
Coverage.start(lines: true, branches: true)
at_exit do
  snapshot = CliCoverage.snapshot(root)
  unless snapshot.empty?
    File.write(File.join(directory, "#{Process.pid}.json"), JSON.generate(snapshot))
  end
end
