# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "tmpdir"
require "yaml"
require_relative "../scripts/ci/coverage/publication"

class CoveragePublicationTest < Minitest::Test
  Publisher = CliCoverage::Publication
  ROOT = File.expand_path("..", __dir__)

  def setup
    @run = {
      "repository" => { "full_name" => Publisher::REPO }, "head_repository" => { "full_name" => Publisher::REPO },
      "path" => ".github/workflows/opsd-release-please.yml", "event" => "push", "head_branch" => "main",
      "status" => "completed", "conclusion" => "success", "head_sha" => "a" * 40,
      "id" => 101, "run_number" => 10, "run_attempt" => 1,
      "run_started_at" => "2026-12-19T23:59:00Z", "updated_at" => "2026-12-20T00:02:00Z"
    }
    counts = { "lines" => { "covered" => 5, "total" => 6 }, "branches" => { "covered" => 3, "total" => 5 } }
    @report = { "suite" => "cli-unit", "passed" => true, "files" => { "lib/example.rb" => counts }, "totals" => counts }
  end

  def test_only_successful_main_pushes_in_the_source_repository_are_eligible
    { "event" => "pull_request", "head_branch" => "feature", "path" => "other.yml",
      "conclusion" => "failure", "status" => "in_progress", "head_repository" => { "full_name" => "fork/cli" } }.each do |key, value|
      assert_raises(RuntimeError, key) { Publisher.source(@run.merge(key => value)) }
    end
    workflow = YAML.safe_load_file(File.join(ROOT, ".github/workflows/opsd-cli-coverage.yml"))
    assert_equal ["workflow_run"], workflow.fetch(true).keys
    assert_equal ["Release Please"], workflow.dig(true, "workflow_run", "workflows")
    assert_equal ["main"], workflow.dig(true, "workflow_run", "branches")
    assert_includes workflow.dig("jobs", "publish", "if"), "conclusion == 'success'"
  end

  def test_failed_or_inconsistent_results_cannot_be_published
    [@report.merge("passed" => false), @report.merge("suite" => "other"), @report.merge("files" => {}),
     @report.merge("totals" => {}), @report.merge("passed" => "true")].each do |invalid|
      assert_raises(RuntimeError) { Publisher.checked_totals(invalid) }
    end
    @report["totals"]["lines"]["covered"] = 7
    assert_raises(RuntimeError) { Publisher.checked_totals(@report) }
  end

  def test_attempt_order_never_promotes_a_rerun_of_an_older_push
    previous = Publisher.source(@run)
    assert Publisher.newer?(@run.merge("run_attempt" => 2), previous)
    refute Publisher.newer?(@run.merge("run_number" => 9, "run_attempt" => 99), previous)
    refute Publisher.newer?(@run, previous)
  end

  def test_publication_is_atomic_and_preserves_history_and_the_source_checkout
    Dir.mktmpdir("opsd coverage ") do |dir|
      @dir = dir
      git("init", "-q", "-b", "main")
      git("init", "-q", "--bare", "remote.git")
      git("remote", "add", "origin", File.join(dir, "remote.git"))
      FileUtils.mkdir_p(File.join(dir, "scripts/ci"))
      FileUtils.cp_r(File.join(ROOT, "scripts/ci/coverage"), File.join(dir, "scripts/ci"))
      write("README.md", "untouched\n")
      git("add", "README.md")
      before = git("write-tree")
      write("coverage.json", JSON.generate(@report))
      git("add", "coverage.json")
      git("archive", "--format=zip", "--output=report.zip", git("write-tree").strip, "coverage.json")
      git("rm", "--cached", "-q", "coverage.json")
      @artifact = {
        "name" => "cli-unit-coverage", "expired" => false, "created_at" => "2026-12-20T00:01:00Z",
        "workflow_run" => @run.slice("id", "head_sha", "head_branch"),
        "digest" => "sha256:#{Digest::SHA256.file(File.join(dir, 'report.zip')).hexdigest}"
      }
      publish
      first = tip
      assert_equal %w[README.md coverage.svg report.json], remote("ls-tree", "--name-only", first).split
      readme = remote("show", "#{first}:README.md")
      svg = remote("show", "#{first}:coverage.svg")
      [readme, svg].each do |text|
        %w[83.3% 60.0% 2026-12-20 101].each { |value| assert_includes text, value }
      end
      assert_includes readme, "/actions/runs/101/attempts/1"
      assert_includes readme, "/commit/#{@run['head_sha']}"
      assert_equal @report["totals"], JSON.parse(remote("show", "#{first}:report.json")).fetch("totals")

      publish
      publish(run: @run.merge("run_number" => 9, "run_attempt" => 5))
      assert_equal first, tip

      retry_run = @run.merge("run_attempt" => 2)
      [[], [@artifact.merge("expired" => true)], [@artifact.merge("digest" => "bad")],
       [@artifact.merge("created_at" => "2026-12-18T00:00:00Z")],
       [@artifact.merge("workflow_run" => @artifact["workflow_run"].merge("head_sha" => "b" * 40))]].each do |artifacts|
        publish(run: retry_run, artifacts: artifacts, success: false)
        assert_equal first, tip
      end
      publish(run: retry_run)
      assert_equal first, remote("rev-parse", "#{tip}^").strip
      assert_includes remote("show", "#{tip}:README.md"), "/actions/runs/101/attempts/2"
      assert_equal "untouched\n", File.read(File.join(dir, "README.md"))
      assert_equal before, git("write-tree")
      assert_equal "refs/heads/cli-coverage", remote("for-each-ref", "--format=%(refname)").strip
    end
  end

  private

  def write(name, body)
    File.write(File.join(@dir, name), body)
  end

  def git(*args)
    result, status = Open3.capture2e("git", *args, chdir: @dir)
    raise result unless status.success?

    result
  end

  def remote(*args)
    git("--git-dir=remote.git", *args)
  end

  def tip
    remote("rev-parse", "refs/heads/cli-coverage").strip
  end

  def publish(run: @run, artifacts: [@artifact], success: true)
    write("run.json", JSON.generate(run))
    write("artifacts.json", JSON.generate("artifacts" => artifacts))
    env = { "GIT_AUTHOR_NAME" => "Test", "GIT_COMMITTER_NAME" => "Test",
            "GIT_AUTHOR_EMAIL" => "test@example.test", "GIT_COMMITTER_EMAIL" => "test@example.test",
            "GIT_ALLOW_PROTOCOL" => "file", "PATH" => "#{File.dirname(RbConfig.ruby)}:#{ENV.fetch('PATH')}" }
    output, status = Open3.capture2e(env, "sh", File.join(ROOT, "scripts/ci/publish_cli_coverage.sh"), @dir, chdir: @dir)
    assert_equal success, status.success?, output
  end
end
