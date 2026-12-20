# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

# Exercise the locked RuboCop and the baseline reader without changing the checkout.
Dir.mktmpdir("opsd-rubocop") do |dir|
  FileUtils.cp(".rubocop.yml", dir)
  FileUtils.mkdir_p(File.join(dir, "lib"))
  FileUtils.mkdir_p(File.join(dir, "ci/rubocop"))
  baseline = File.join(dir, "ci/rubocop/baseline.yml")
  File.write(baseline, <<~YAML)
    complexity:
      lib/example.rb#existing: 11
    lint: []
  YAML

  check = lambda do |source, expected_status, *diagnostics|
    File.write(File.join(dir, "lib/example.rb"), source)
    output, status = Open3.capture2e(RbConfig.ruby, File.join(__dir__, "check.rb"), chdir: dir)
    abort output unless status.exitstatus == expected_status
    diagnostics.each { |text| abort "Expected #{text.inspect} in:\n#{output}" unless output.include?(text) }
  end

  branches = (1..10).map { |i| "  return #{i} if x == #{i}\n" }.join
  existing = "def existing(x)\n#{branches}end\n"
  check.call("# unrelated edit\n#{existing}", 0, "No new offenses")
  check.call("def broken\n  return 1\n  puts 2\nend\n#{existing}", 1, "lib/example.rb:3:3: Lint/UnreachableCode")
  check.call(existing.sub("end", "  return 0 if x.zero?\nend"), 1,
             "lib/example.rb:1:1: Metrics/CyclomaticComplexity", "Previous score: 11")
  check.call(existing.sub("existing", "another") + existing, 1, "lib/example.rb:1:1: Metrics/CyclomaticComplexity")
  check.call("def existing(x) = x\n", 1, "Remove resolved entries", "lib/example.rb#existing")

  File.write(baseline, <<~YAML)
    complexity: {}
    lint:
      - [lib/example.rb, Lint/UnreachableCode, "puts 2"]
  YAML
  known = "def first\n  return 1\n  puts 2\nend\n"
  check.call("# unrelated edit\n#{known}", 0, "No new offenses")
  check.call(known + known.sub("first", "second"), 1, "lib/example.rb:7:3: Lint/UnreachableCode")
end
puts "RuboCop baseline examples passed."
