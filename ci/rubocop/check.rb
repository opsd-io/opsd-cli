# frozen_string_literal: true

require "json"
require "open3"
require "yaml"

baseline = YAML.safe_load_file("ci/rubocop/baseline.yml")
limits = baseline.fetch("complexity")
warnings = baseline.fetch("lint")

files = Dir["lib/**/*.rb"].sort
abort "No Ruby sources found under lib/" if files.empty?
output, status = Open3.capture2("rubocop", "--config", ".rubocop.yml", "--format", "json",
                                "--raise-cop-error", "--cache", "false", "--ignore-parent-exclusion", *files)
abort "RuboCop failed (#{status})" unless [0, 1].include?(status.exitstatus)
report = JSON.parse(output).fetch("files")
abort "RuboCop did not inspect all Ruby sources" unless report.map { |file| file.fetch("path") }.sort == files

failures = 0
report.each do |file|
  path = file.fetch("path")
  file.fetch("offenses").each do |offense|
    cop = offense.fetch("cop_name")
    message = offense.fetch("message")
    line, column = offense.fetch("location").fetch_values("line", "column")
    # Consume each exception once. A duplicate or an unfamiliar diagnostic must fail.
    if cop == "Metrics/CyclomaticComplexity" && (match = message.match(/for `([^`]+)` .* \[(\d+)\/\d+\]\z/))
      key = "#{path}##{match[1]}"
      limit = limits.delete(key)
      next if limit && match[2].to_i <= limit

      message += " Previous score: #{limit}." if limit
    elsif cop.start_with?("Lint/")
      source = File.readlines(path).fetch(line - 1).strip
      index = warnings.index([path, cop, source])
      if index
        warnings.delete_at(index)
        next
      end
    end

    warn "#{path}:#{line}:#{column}: #{cop}: #{message}"
    failures += 1
  end
end

unless limits.empty? && warnings.empty?
  warn "Remove resolved entries from ci/rubocop/baseline.yml:"
  warn limits.keys, warnings.map(&:inspect)
  failures += 1
end
abort "RuboCop found changes outside the reviewed baseline." if failures.positive?
puts "RuboCop checked #{files.size} files. No new offenses."
