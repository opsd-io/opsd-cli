# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../scripts/ci/coverage/release"

class ReleaseCoverageTest < Minitest::Test
  Release = CliCoverage::Release
  ROOT = File.expand_path("..", __dir__)

  def setup
    @env = { "GITHUB_REPOSITORY" => "opsd-io/opsd-cli", "GITHUB_EVENT_NAME" => "push",
             "GITHUB_REF" => "refs/heads/main", "GITHUB_SHA" => "a" * 40,
             "GITHUB_RUN_ID" => "101", "GITHUB_RUN_ATTEMPT" => "2" }
    files = { "lib/example.rb" => { "lines" => { "covered" => 5, "total" => 6 },
                                    "branches" => { "covered" => 3, "total" => 5 } } }
    @report = { "suite" => "cli-unit", "passed" => true, "files" => files,
                "totals" => CliCoverage.totals(files), "source" => Release.source(@env).merge("date" => "2026-12-20") }
    @readme = File.read(File.join(ROOT, "README.md"))
  end

  def test_release_snapshot_is_traceable_and_idempotent
    updated = Release.update(@report, @readme, "0.5.0", env: @env)
    assert_includes updated, "CLI%20lines-83.3%25"
    assert_includes updated, "CLI%20branches-60.0%25"
    assert_includes updated, "CLI 0.5.0 · unit tests · 2026-12-20 UTC"
    assert_equal 3, updated.scan("https://github.com/opsd-io/opsd-cli/actions/runs/101/attempts/2").size
    assert_includes updated, "/commit/#{@env.fetch('GITHUB_SHA')}"
    assert_equal @readme.partition(Release::START).first, updated.partition(Release::START).first
    assert_equal @readme.partition(Release::FINISH).last, updated.partition(Release::FINISH).last
    assert_equal updated, Release.update(@report, updated, "0.5.0", env: @env)
  end

  def test_pr_fork_and_other_branches_are_ineligible_even_with_a_matching_report
    { "GITHUB_EVENT_NAME" => "pull_request", "GITHUB_REF" => "refs/heads/topic",
      "GITHUB_REPOSITORY" => "fork/opsd-cli" }.each do |key, value|
      env = @env.merge(key => value)
      report = @report.merge("source" => @report["source"].merge(Release.source(env)))
      assert_raises(RuntimeError) { Release.update(report, @readme, "0.5.0", env: env) }
    end
  end

  def test_stale_failed_or_invalid_reports_cannot_replace_the_block
    { "run_id" => "100", "run_attempt" => "1", "sha" => "b" * 40 }.each do |key, value|
      stale = @report.merge("source" => @report["source"].merge(key => value))
      assert_raises(RuntimeError) { Release.update(stale, @readme, "0.5.0", env: @env) }
    end
    [@report.merge("passed" => false), @report.merge("suite" => "other"), @report.merge("files" => {}),
     @report.merge("totals" => {})].each do |invalid|
      assert_raises(RuntimeError) { Release.update(invalid, @readme, "0.5.0", env: @env) }
    end
    ["no markers", @readme * 2, @readme.sub(Release::FINISH, "")].each do |invalid|
      assert_raises(RuntimeError) { Release.update(@report, invalid, "0.5.0", env: @env) }
    end
  end

  def test_unavailable_report_leaves_readme_untouched
    Dir.mktmpdir do |dir|
      readme = File.join(dir, "README.md")
      File.write(readme, @readme)
      script = File.join(ROOT, "scripts/ci/coverage/release.rb")
      _, status = Open3.capture2e(@env, RbConfig.ruby, script, File.join(dir, "absent.json"), readme, "0.5.0")
      refute status.success?
      assert_equal @readme, File.read(readme)
    end
  end
end
