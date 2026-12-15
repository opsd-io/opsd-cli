# frozen_string_literal: true

require "json"
require "tmpdir"
require "open3"
require "minitest/autorun"

class CliVerifyLifecycleTest < Minitest::Test
  def test_verify_lifecycle_passes_for_the_documented_snapshot
    guide = File.read(File.expand_path("../docs/reference/commands.md", __dir__))
    example = guide.split("#### Check the versions you actually use").fetch(1)
    snapshot = JSON.parse(example[/^```json\n(.*?)^```/m, 1])
    stdout = run_verification(snapshot, 0)
    assert_includes stdout, "Lifecycle is compatible:"
    assert_includes stdout, "provider module: supported (v0.3.0)"
    assert_includes stdout, "OpenTofu: supported (1.12.6)"
    assert_includes stdout, "managed policy data: supported (2)"
    refute_includes stdout, "Warnings:"
  end

  def test_verify_lifecycle_warns_for_deprecated_policy_data
    stdout = verify_snapshot(policy_version: "1")
    assert_includes stdout, "Lifecycle is compatible:"
    assert_includes stdout, "Warnings:"
    assert_includes stdout, "[OPSD-LIFECYCLE-DEPRECATED]"
    assert_includes stdout, "deprecated (1) -> 2"
  end

  def test_unsupported_policy_has_an_upgrade_path
    output = verify_snapshot(policy_version: "0", exit_code: 1)
    assert_includes output, "[OPSD-LIFECYCLE-UNSUPPORTED]"
    assert_includes output, "upgrade to 1"
  end

  def test_unknown_versions_are_not_offered_an_unverified_upgrade
    output = verify_snapshot(provider_version: "v9.9.9", tofu_version: "1.12.7", exit_code: 1)
    assert_includes output, "Lifecycle verification failed:"
    assert_equal 2, output.scan("[OPSD-LIFECYCLE-UNKNOWN-VERSION]").size
    assert_includes output, "provider module version v9.9.9"
    assert_includes output, "OpenTofu version 1.12.7"
    assert_includes output, "Supported versions: v0.3.0"
    assert_includes output, "Supported versions: 1.12.6"
    refute_includes output, "upgrade to"
    refute_includes output, "OPSD-LIFECYCLE-UPGRADE-MISSING"
  end

  def test_known_unsupported_version_without_a_qualified_upgrade_path
    output = verify_snapshot(tofu_version: "1.10.0", exit_code: 1)
    assert_includes output, "[OPSD-LIFECYCLE-UPGRADE-MISSING]"
    assert_includes output, "No upgrade path is available for OpenTofu version 1.10.0"
    refute_includes output, "upgrade to"
  end

  private

  def verify_snapshot(provider_version: "v0.3.0", tofu_version: "1.12.6", policy_version: "2", exit_code: 0)
    run_verification({ provider: "digitalocean", provider_version:, tofu_version:, policy_version: }, exit_code)
  end

  def run_verification(snapshot, exit_code)
    Dir.mktmpdir("opsd-lifecycle") do |workspace|
      root = File.expand_path("..", __dir__)
      File.write(File.join(workspace, "snapshot.json"), JSON.generate(snapshot))
      env = { "OPSD_APP_ROOT" => root, "OPSD_WORKSPACE_ROOT" => workspace, "RUBY_BIN" => RbConfig.ruby }
      output, status = Open3.capture2e(env, File.join(root, "bin/opsd"), "verify", "lifecycle", "snapshot.json", chdir: workspace)
      assert_equal exit_code, status.exitstatus, output
      output
    end
  end
end
