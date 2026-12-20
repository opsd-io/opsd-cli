# frozen_string_literal: true

require "digest"
require "open3"
require "time"
require_relative "report"

module CliCoverage
  module Publication
    module_function

    REPO = "opsd-io/opsd-cli"
    URL = "https://github.com/#{REPO}"

    def source(run)
      unless run.values_at("path", "event", "head_branch", "status", "conclusion") ==
             [".github/workflows/opsd-release-please.yml", "push", "main", "completed", "success"] &&
             run.dig("repository", "full_name") == REPO && run.dig("head_repository", "full_name") == REPO
        raise "Expected a successful Release Please push to main"
      end

      data = run.slice("id", "run_number", "run_attempt", "head_sha")
      data.fetch_values("id", "run_number", "run_attempt").each do |number|
        raise "Invalid run identifier" unless number.is_a?(Integer) && number.positive?
      end
      raise "Invalid commit" unless /\A[0-9a-f]{40}\z/.match?(data.fetch("head_sha"))

      data
    end

    def newer?(current, previous)
      keys = %w[run_number run_attempt]
      (current.fetch_values(*keys) <=> previous.fetch_values(*keys)).positive?
    end

    def read_report(directory, run)
      artifacts = JSON.parse(File.read(File.join(directory, "artifacts.json"))).fetch("artifacts")
      raise "Expected one CLI coverage artifact" unless artifacts.size == 1

      artifact = artifacts.first
      origin = artifact.fetch("workflow_run")
      created = Time.iso8601(artifact.fetch("created_at"))
      unless artifact["name"] == "cli-unit-coverage" && artifact["expired"] == false &&
             origin.values_at("id", "head_sha", "head_branch") == run.fetch_values("id", "head_sha", "head_branch") &&
             created.between?(Time.iso8601(run.fetch("run_started_at")), Time.iso8601(run.fetch("updated_at")))
        raise "Missing or mismatched CLI coverage artifact for this attempt"
      end

      archive = File.join(directory, "report.zip")
      raise "Coverage artifact digest mismatch" unless artifact["digest"] == "sha256:#{Digest::SHA256.file(archive).hexdigest}"

      # Only read the expected JSON member. Never extract or execute archive paths.
      json, status = Open3.capture2("unzip", "-p", archive, "coverage.json")
      raise "Missing coverage.json" unless status.success?

      [JSON.parse(json), created.utc.to_date.to_s]
    end

    def checked_totals(report)
      raise "CLI unit suite did not pass" unless report["suite"] == "cli-unit" && report["passed"] == true

      files = report.fetch("files")
      raise "Empty coverage report" unless files.is_a?(Hash) && !files.empty?

      files.each_value do |row|
        %w[lines branches].each do |kind|
          covered, total = row.fetch(kind).fetch_values("covered", "total")
          unless total.is_a?(Integer) && covered.is_a?(Integer) && covered.between?(0, total)
            raise "Invalid #{kind} counts"
          end
        end
      end
      totals = CliCoverage.totals(files)
      unless totals == report.fetch("totals") && totals.values.all? { |counts| counts.fetch("total").positive? }
        raise "Inconsistent coverage totals"
      end

      totals
    end

    def badge(data)
      lines, branches = data.fetch("totals").fetch_values("lines", "branches").map do |counts|
        CliCoverage.metric(counts).split.first
      end
      source = "#{data.fetch('date')} · ##{data.fetch('id')}"
      <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="463" height="22" role="img" aria-labelledby="title">
          <title id="title">CLI unit coverage: #{lines} lines, #{branches} branches · #{source}</title>
          <rect width="463" height="22" rx="4" fill="#394554"/>
          <path fill="#007c70" d="M66 0h60v22H66z"/>
          <path fill="#306ca5" d="M208 0h60v22h-60z"/>
          <g font-family="Verdana,DejaVu Sans,sans-serif" font-size="11" text-anchor="middle" fill="#fff">
            <text x="33" y="15">CLI lines</text>
            <text x="96" y="15">#{lines}</text>
            <text x="167" y="15">CLI branches</text>
            <text x="238" y="15">#{branches}</text>
            <text x="365" y="15">#{source}</text>
          </g>
        </svg>
      SVG
    end

    def markdown(data)
      id, attempt, sha = data.fetch_values("id", "run_attempt", "head_sha")
      <<~MD
        # CLI unit coverage

        ![Line and branch coverage](./coverage.svg)

        [Run ##{id}, attempt #{attempt}](#{URL}/actions/runs/#{id}/attempts/#{attempt}) · [main at `#{sha}`](#{URL}/commit/#{sha}) · #{data.fetch("date")} UTC

        | Metric | Covered |
        | --- | ---: |
        | Lines | #{CliCoverage.metric(data.dig("totals", "lines"))} |
        | Branches | #{CliCoverage.metric(data.dig("totals", "branches"))} |

        [Coverage methodology](#{URL}/blob/#{sha}/CONTRIBUTING.md#local-setup) · [Snapshot data](./report.json)
      MD
    end

    def publish(directory, previous, destination)
      run = JSON.parse(File.read(File.join(directory, "run.json")))
      data = source(run)
      if File.exist?(previous) && !newer?(data, JSON.parse(File.read(previous)))
        puts "Coverage is already current or newer."
        return
      end

      report, date = read_report(directory, run)
      data.merge!("date" => date, "suite" => "cli-unit", "totals" => checked_totals(report))
      File.write(File.join(destination, "coverage.svg"), badge(data))
      File.write(File.join(destination, "README.md"), markdown(data))
      File.write(File.join(destination, "report.json"), JSON.pretty_generate(data) + "\n")
    end
  end
end

CliCoverage::Publication.publish(*ARGV) if $PROGRAM_NAME == __FILE__
