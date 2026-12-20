# frozen_string_literal: true

require "date"
require_relative "report"

module CliCoverage
  module Release
    module_function

    START = "<!-- cli-coverage:start -->"
    FINISH = "<!-- cli-coverage:end -->"
    FIELDS = %w[repository event_name ref sha run_id run_attempt].freeze

    def source(env)
      FIELDS.to_h { |key| [key, env.fetch("GITHUB_#{key.upcase}")] }
    end

    def update(report, readme, version, env: ENV)
      current = source(env)
      unless current.values_at("repository", "event_name", "ref") == %w[opsd-io/opsd-cli push refs/heads/main] &&
             report.fetch("source").slice(*FIELDS) == current
        raise "Coverage must come from this main push and run attempt"
      end
      sha, run, attempt = current.fetch_values("sha", "run_id", "run_attempt")
      raise "Invalid source commit" unless sha.match?(/\A[0-9a-f]{40}\z/)
      raise "Invalid run" unless [run, attempt].all? { |id| id.match?(/\A[1-9]\d*\z/) }
      raise "Invalid release version" unless version.match?(/\A\d+\.\d+\.\d+(?:-[\w.-]+)?(?:\+[\w.-]+)?\z/)

      date = Date.iso8601(report.fetch("source").fetch("date")).iso8601
      lines, branches = percentages(report)
      repo = "https://github.com/#{current.fetch('repository')}"
      url = "#{repo}/actions/runs/#{run}/attempts/#{attempt}"
      block = <<~MD
        [![CLI lines covered #{lines}%](https://img.shields.io/badge/CLI%20lines-#{lines}%25-007c70)](#{url})
        [![CLI branches covered #{branches}%](https://img.shields.io/badge/CLI%20branches-#{branches}%25-306ca5)](#{url})
        [CLI #{version} · unit tests · #{date} UTC](#{url}) · [source `#{sha[0, 8]}`](#{repo}/commit/#{sha})
      MD

      before, start, rest = readme.partition(START)
      _, finish, after = rest.partition(FINISH)
      if start.empty? || finish.empty? || readme.scan(START).size != 1 || readme.scan(FINISH).size != 1
        raise "Expected exactly one CLI coverage block in README.md"
      end
      "#{before}#{START}\n#{block}#{FINISH}#{after}"
    end

    def percentages(report)
      raise "CLI unit suite did not pass" unless report["suite"] == "cli-unit" && report["passed"] == true

      files = report.fetch("files")
      raise "Empty CLI coverage report" unless files.is_a?(Hash) && !files.empty?

      totals = CliCoverage.totals(files)
      raise "Inconsistent coverage totals" unless totals == report.fetch("totals")

      totals.fetch_values("lines", "branches").map do |counts|
        covered, total = counts.fetch_values("covered", "total")
        unless total.is_a?(Integer) && total.positive? && covered.is_a?(Integer) && covered.between?(0, total)
          raise "Invalid coverage counts"
        end
        CliCoverage.percentage(counts)
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  path, readme, version = ARGV
  updated = CliCoverage::Release.update(JSON.parse(File.read(path)), File.read(readme), version)
  File.write(readme, updated)
end
