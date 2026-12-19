# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"

class CliCoverageTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_cli_children_cover_both_sides_once_and_unloaded_code_counts_even_on_failure
    Dir.mktmpdir("opsd-coverage-fixture") do |dir|
      %w[bin lib/opsd scripts/ci test].each { |name| FileUtils.mkdir_p(File.join(dir, name)) }
      %w[.ruby-version bin/opsd scripts/ci/coverage scripts/ci/run_cli_coverage.rb
         scripts/ci/run_unit_cli_tests.sh].each do |name|
        FileUtils.cp_r(File.join(ROOT, name), File.join(dir, name))
      end
      File.write(File.join(dir, "lib/opsd/cli.rb"), <<~'CODE')
        module OPSd
          class CLI
            def self.run(argv)
              argv.empty? ? 1 : 2
            end
          end
        end
      CODE
      File.write(File.join(dir, "lib/unloaded.rb"), 'raise "never executed" if ENV["UNUSED"]' + "\n")
      File.write(File.join(dir, "test/fixture_test.rb"), <<~'CODE')
        system("bin/opsd", exception: true)
        system("bin/opsd", "other", exception: true)
        exit 7
      CODE
      # Isolate this nested test from the outer suite's coverage session.
      env = { "RUBYOPT" => nil, "RUBYLIB" => nil, "RUBY_BIN" => RbConfig.ruby }
      out, err, status = Open3.capture3(env, RbConfig.ruby, "scripts/ci/run_cli_coverage.rb", chdir: dir)
      assert_equal 7, status.exitstatus, out + err
      report = JSON.parse(File.read(File.join(dir, ".tmp/cli-coverage/coverage.json")))
      assert_equal false, report.fetch("passed")
      assert_equal 2, report.fetch("processes")
      assert_equal({ "covered" => 2, "total" => 2 }, report.dig("files", "lib/opsd/cli.rb", "branches"))
      never = report.fetch("files").fetch("lib/unloaded.rb")
      assert_equal 0, never.dig("lines", "covered")
      assert_operator never.dig("lines", "total"), :>, 0
      assert_equal({ "covered" => 0, "total" => 2 }, never.fetch("branches"))
      assert_equal({ "covered" => 2, "total" => 4 }, report.dig("totals", "branches"))
    end
  end
end
