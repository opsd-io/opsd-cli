# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/ci/qualify_module_release"

class ModuleReleaseQualificationTest < Minitest::Test
  CLI = "a" * 40
  COMMIT = "b" * 40
  TESTS = "f" * 40
  REF = "refs/tags/v0.3.0"

  def setup
    @check = OPSd::ModuleReleaseQualification.new
    @dir = Pathname(Dir.mktmpdir)
    @outputs = @dir.join("outputs")
    @record = @dir.join("release-pair.json")
    @summary = @dir.join("summary")
    @vars = { "HEAD_SHA" => CLI, "GITHUB_RUN_ATTEMPT" => "1", "RUNNER_TEMP" => @dir.to_s,
              "GITHUB_OUTPUT" => @outputs.to_s, "GITHUB_STEP_SUMMARY" => @summary.to_s }
    @previous = @vars.keys.to_h { |key| [key, ENV[key]] }
    ENV.update(@vars)
  end

  def teardown
    ENV.update(@previous)
    @dir.rmtree
  end

  def test_annotated_tag_and_retry_preserve_the_pair
    run_check(listing: "#{'c' * 40} #{REF}\n#{COMMIT} #{REF}^{}")
    assert_equal({ "cli" => CLI, "tests" => TESTS, "tag" => "v0.3.0", "modules" => COMMIT,
                   "tofu_version" => "1.12.6", "policy_version" => "2" }, JSON.parse(@record.read))
    [CLI, COMMIT, TESTS, "v0.3.0", "1.12.6", "Managed policies `2`"].each { |value| assert_includes @summary.read, value }
    assert_equal "modules-sha=#{COMMIT}\ntests-sha=#{TESTS}\n", @outputs.read
    ENV["GITHUB_RUN_ATTEMPT"] = "2"
    run_check
    @outputs.unlink
    assert_match(/new qualification/, assert_raises(RuntimeError) { run_check(listing: "#{'e' * 40} #{REF}") }.message)
    refute @outputs.exist?
  end

  def test_never_falls_back_to_main_or_an_unpublished_tag
    assert_match(/published stable/, assert_raises(RuntimeError) { run_check(tag: "") }.message)
    assert_match(/published stable/, assert_raises(RuntimeError) { run_check(tag: "v1.2.4-rc1") }.message)
    assert_match(/resolve published/, assert_raises(RuntimeError) { run_check(listing: "#{COMMIT} refs/heads/main") }.message)
    refute @outputs.exist?
  end

  def test_missing_retry_record_and_wrong_checkout_block_dispatch
    ENV["GITHUB_RUN_ATTEMPT"] = "2"
    assert_match(/new qualification/, assert_raises(RuntimeError) { run_check }.message)
    ENV["HEAD_SHA"] = "d" * 40
    assert_match(/Checkout/, assert_raises(RuntimeError) { run_check }.message)
    refute @outputs.exist?
  end

  def test_clean_init_rejects_a_different_rendered_commit
    error = assert_raises(RuntimeError) { run_check(rendered: "d" * 40) }
    assert_match(%r{preview/opsd.lock.yaml}, error.message)
    refute @outputs.exist?
    refute @record.exist?
  end

  def test_unqualified_module_or_tool_blocks_dispatch_before_recording_a_pair
    error = assert_raises(RuntimeError) { run_check(tag: "v9.9.9", listing: "#{COMMIT} refs/tags/v9.9.9") }
    assert_includes error.message, "OPSD-LIFECYCLE-UNKNOWN-VERSION"
    assert_includes error.message, "provider module version v9.9.9"
    error = assert_raises(RuntimeError) { run_check(tofu: "1.12.7") }
    assert_includes error.message, "OpenTofu version 1.12.7"
    refute @outputs.exist?
    refute @record.exist?
  end

  def test_deprecation_warnings_block_new_releases
    store = OPSd::ContractStore.new(app_root: OPSd::ModuleReleaseQualification::ROOT)
    versions = store.lifecycle_managed_policies.fetch("versions")
    versions["deprecated"] = versions.fetch("supported")
    versions["supported"] = []
    OPSd::ContractStore.stub(:new, store) do
      error = assert_raises(RuntimeError) { run_check }
      assert_includes error.message, "OPSD-LIFECYCLE-DEPRECATED"
    end
    refute @outputs.exist?
    refute @record.exist?
  end

  def test_unresolved_or_changed_test_revision_blocks_dispatch
    assert_match(/test revision/, assert_raises(RuntimeError) { run_check(tests: "main") }.message)
    refute @record.exist?
    run_check
    ENV["GITHUB_RUN_ATTEMPT"] = "2"
    @outputs.unlink
    assert_match(/new qualification/, assert_raises(RuntimeError) { run_check(tests: "e" * 40) }.message)
    refute @outputs.exist?
  end

  def test_retry_rejects_a_changed_tool_version
    run_check
    ENV["GITHUB_RUN_ATTEMPT"] = "2"
    @outputs.unlink
    assert_match(/new qualification/, assert_raises(RuntimeError) { run_check(tofu: "1.12.7") }.message)
    refute @outputs.exist?
  end

  private

  def run_check(tests: TESTS, tag: "v0.3.0", listing: "#{COMMIT} #{REF}", rendered: COMMIT, tofu: "1.12.6")
    fake = lambda do |*args, **options|
      case args.first
      when "git"
        args[1] == "rev-parse" ? CLI : listing
      when "tofu"
        assert_equal %w[tofu version -json], args
        JSON.generate("terraform_version" => tofu)
      when "gh"
        args[2] == "repos/opsd-io/integration-tests/commits/main" ? tests : tag
      else
        assert options.fetch(:unsetenv_others)
        refute args.first.keys.any? { |key| key.start_with?("OPSD_MODULES_") }
        root = Pathname(options.fetch(:chdir))
        pin = { "repo" => OPSd::ModuleReleaseQualification::URL, "version" => tag, "commit" => COMMIT }
        case args[2]
        when "init"
          root.join("demo.yaml").write(YAML.dump("spec" => { "origin" => { "modules" => pin } }))
        when "render"
          root.join("opsd.lock.yaml").write(YAML.dump("provider_modules" => pin))
          root.join("preview").mkpath
          root.join("preview/opsd.lock.yaml").write(YAML.dump("provider_modules" => pin.merge("commit" => rendered)))
        end
      end
    end
    @check.stub(:command, fake) { @check.run }
  end
end
