# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/ci/qualify_module_release"

class ModuleReleaseQualificationTest < Minitest::Test
  CLI = "a" * 40
  COMMIT = "b" * 40
  REF = "refs/tags/v1.2.3"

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
    assert_equal({ "cli" => CLI, "tag" => "v1.2.3", "modules" => COMMIT }, JSON.parse(@record.read))
    [CLI, COMMIT, "v1.2.3"].each { |value| assert_includes @summary.read, value }
    assert_equal "modules-sha=#{COMMIT}\n", @outputs.read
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

  private

  def run_check(tag: "v1.2.3", listing: "#{COMMIT} #{REF}", rendered: COMMIT)
    fake = lambda do |*args, **options|
      case args.first
      when "git"
        args[1] == "rev-parse" ? CLI : listing
      when "gh"
        tag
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
