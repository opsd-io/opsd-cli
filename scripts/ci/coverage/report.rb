# frozen_string_literal: true

require "coverage"
require "json"

module CliCoverage
  module_function

  def snapshot(root)
    prefix = File.realpath(root) + "/"
    Coverage.result.each_with_object({}) do |(file, counters), files|
      path = File.expand_path(file)
      next unless path.start_with?(prefix + "lib/") && path.end_with?(".rb")

      files[path.delete_prefix(prefix)] = {
        "lines" => counters.fetch(:lines).compact,
        "branches" => counters.fetch(:branches).values.flat_map(&:values)
      }
    end
  end

  def baseline(root)
    # Compile without executing so even files never required by tests count.
    Coverage.start(lines: true, branches: true)
    Dir.glob(File.join(root, "lib/**/*.rb")).each { |path| RubyVM::InstructionSequence.compile_file(path) }
    snapshot(root)
  end

  def merge!(files, snapshot)
    snapshot.each do |path, counters|
      files.fetch(path).each do |kind, totals|
        hits = counters.fetch(kind)
        raise "Inconsistent #{kind} for #{path}" unless totals.length == hits.length

        hits.each_with_index { |count, index| totals[index] += count }
      end
    end
  end

  def summarize(files)
    files.sort.to_h.transform_values do |counts|
      counts.transform_values { |values| { "covered" => values.count(&:positive?), "total" => values.size } }
    end
  end

  def totals(summary)
    %w[lines branches].to_h do |kind|
      [kind, %w[covered total].to_h { |key| [key, summary.values.sum { |row| row.fetch(kind).fetch(key) }] }]
    end
  end

  def percentage(counts)
    format("%.1f", 100.0 * counts.fetch("covered") / counts.fetch("total"))
  end

  def metric(counts)
    covered, total = counts.values_at("covered", "total")
    return "n/a" if total.zero?

    "#{percentage(counts)}% (#{covered}/#{total})"
  end

  def markdown(report)
    rows = ["## Ruby CLI unit coverage", "",
            "Suite #{report.fetch('passed') ? 'passed' : 'failed'} · Ruby #{report.fetch('ruby')} · #{report.fetch('processes')} processes · #{report.fetch('files').size} files", "",
            "| File | Lines | Branches |", "| --- | ---: | ---: |"]
    { "**Total**" => report.fetch("totals") }.merge(report.fetch("files")).each do |name, row|
      rows << "| #{name} | #{metric(row.fetch('lines'))} | #{metric(row.fetch('branches'))} |"
    end
    rows.join("\n") + "\n"
  end
end
