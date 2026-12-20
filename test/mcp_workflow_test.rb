# frozen_string_literal: true

require "minitest/autorun"
require "yaml"

class McpWorkflowTest < Minitest::Test
  WORKFLOWS = File.expand_path("../.github/workflows", __dir__)
  MCP = YAML.safe_load_file(File.join(WORKFLOWS, "opsd-mcp-protocol.yml"))
  RELEASE = YAML.safe_load_file(File.join(WORKFLOWS, "opsd-release-please.yml"))

  def test_main_push_qualifies_once_before_release
    # Psych reads the unquoted Actions key "on" as true.
    refute MCP.fetch(true).key?("push"), "Release Please already calls MCP on main pushes"
    assert_equal({ "branches" => ["main"] }, RELEASE.fetch(true).fetch("push"))

    jobs = RELEASE.fetch("jobs")
    callers = jobs.select { |_, job| job["uses"] == "./.github/workflows/opsd-mcp-protocol.yml" }
    assert_equal ["mcp-qualification"], callers.keys
    assert_equal true, jobs.dig("release", "with", "update-cli-coverage")
    assert_includes Array(jobs.dig("release", "needs")), "mcp-qualification"
    # Preserve the default success condition, including cancellation handling.
    assert_nil jobs.dig("release", "if")
  end

  def test_unfiltered_pull_requests_manual_runs_and_reusable_calls_remain_available
    events = MCP.fetch(true)
    assert_nil events.fetch("pull_request")
    assert events.key?("workflow_dispatch")
    assert events.key?("workflow_call")
  end

  def test_one_protocol_job_and_two_required_bundle_jobs_check_the_event_commit
    jobs = MCP.fetch("jobs")
    assert_nil jobs.dig("protocol", "strategy", "matrix")
    assert_equal %w[macos-latest ubuntu-latest], jobs.dig("qualification", "strategy", "matrix", "os").sort
    %w[protocol qualification].each do |name|
      job = jobs.fetch(name)
      refute job["continue-on-error"]
      assert_nil job["if"]
      checkout = job.fetch("steps").find { |step| step["uses"].to_s.start_with?("actions/checkout@") }
      assert_nil checkout.dig("with", "ref"), "Checkout should use the triggering commit"
    end
  end
end
