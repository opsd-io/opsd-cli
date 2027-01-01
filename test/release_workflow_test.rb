# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "yaml"

class ReleaseWorkflowTest < Minitest::Test
  WORKFLOWS = File.expand_path("../.github/workflows", __dir__)
  SHARED = "opsd-io/public-workflows/.github/workflows"
  RELEASE = YAML.safe_load_file(File.join(WORKFLOWS, "opsd-release-please.yml")).fetch("jobs")
  BUNDLE_WORKFLOW = YAML.safe_load_file(File.join(WORKFLOWS, "opsd-release-bundle.yml"))
  BUNDLE = BUNDLE_WORKFLOW.fetch("jobs")
  WEBSITE = YAML.safe_load_file(File.join(WORKFLOWS, "opsd-website-docs.yml")).dig(true, "workflow_call")

  def test_same_immutable_revision_qualifies_both_entry_points
    release = RELEASE.fetch("release")
    bundle = BUNDLE.fetch("bundle")
    revision = release.fetch("uses").split("@").last
    assert_match(/\A[0-9a-f]{40}\z/, revision)
    { "release-please" => release, "cli-release-bundle" => bundle }.each do |workflow, job|
      assert_equal "#{SHARED}/#{workflow}.yml@#{revision}", job.fetch("uses")
      assert_includes job.fetch("name"), revision[0, 12]
      assert_equal true, job.dig("with", "qualify-candidate")
    end
    assert_equal true, release.dig("with", "update-cli-coverage")
    assert_equal true, release.dig("with", "publish-bundle")
    assert_equal "lib/opsd/version.rb", release.dig("with", "version-file")
    assert_equal "${{ inputs.checkout-ref || github.ref }}", bundle.dig("with", "checkout-ref")
  end

  def test_release_please_only_syncs_a_published_tag
    assert_equal "needs.release.outputs.released-tag != ''", RELEASE.dig("website-docs", "if")
    check_website(RELEASE, "release", "${{ needs.release.outputs.released-tag }}")
  end

  def test_tag_push_and_manual_recovery_sync_the_same_tag_after_bundle_success
    triggers = BUNDLE_WORKFLOW.fetch(true)
    assert_includes triggers.dig("push", "tags"), "v*.*.*"
    assert_equal true, triggers.dig("workflow_dispatch", "inputs", "release-tag", "required")
    # With no event filter, GitHub's default success condition applies to both triggers.
    refute BUNDLE.fetch("website-docs").key?("if")
    check_website(BUNDLE, "bundle", "${{ inputs.release-tag || github.ref_name }}")
    assert_equal BUNDLE.dig("website-docs", "with", "release-tag"), BUNDLE.dig("bundle", "with", "release-tag")
  end

  # Only the maintainer's offline update check needs a second repository.
  if ENV["OPSD_PUBLIC_WORKFLOWS_CHECKOUT"]
    def test_pinned_workflows_accept_the_callers_and_keep_the_nested_bundle_on_the_same_revision
      release = check_shared(RELEASE.fetch("release"))
      bundle = check_shared(BUNDLE.fetch("bundle"))
      assert release.fetch("outputs").key?("released-tag")
      nested = pinned_yaml(RELEASE.fetch("release")).dig("jobs", "bundle")
      assert_equal "./.github/workflows/cli-release-bundle.yml", nested.fetch("uses")
      assert_equal "${{ inputs.qualify-candidate }}", nested.dig("with", "qualify-candidate")
      check_inputs(nested, bundle)
    end
  end

  private

  def check_website(jobs, dependency, tag)
    job = jobs.fetch("website-docs")
    assert_equal "./.github/workflows/opsd-website-docs.yml", job.fetch("uses")
    assert_equal dependency, job.fetch("needs")
    assert_equal tag, job.dig("with", "release-tag")
    check_inputs(job, WEBSITE)
    assert_equal WEBSITE.fetch("secrets").keys.sort, job.fetch("secrets").keys.sort
  end

  def pinned_yaml(job)
    name, commit = job.fetch("uses").split("@")
    file = name.delete_prefix("opsd-io/public-workflows/")
    yaml, status = Open3.capture2("git", "-C", ENV.fetch("OPSD_PUBLIC_WORKFLOWS_CHECKOUT"), "show", "#{commit}:#{file}")
    assert status.success?, "Fetch the pinned public-workflows commit before checking the contract"
    YAML.safe_load(yaml)
  end

  def check_shared(job)
    contract = pinned_yaml(job).fetch(true).fetch("workflow_call")
    check_inputs(job, contract)
    contract
  end

  def check_inputs(job, contract)
    inputs = contract.fetch("inputs")
    supplied = job.fetch("with")
    required = inputs.select { |_, definition| definition["required"] }
    assert_empty required.keys - supplied.keys
    assert_empty supplied.keys - inputs.keys
    supplied.each do |name, value|
      next if value.to_s.start_with?("${{")

      assert_equal value.is_a?(String) ? "string" : "boolean", inputs.dig(name, "type"), name
    end
  end
end
