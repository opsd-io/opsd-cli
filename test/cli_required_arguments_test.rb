# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "support/cli_workspace"

class CliRequiredArgumentsTest < Minitest::Test
  include CliWorkspace

  CLI = File.expand_path("../bin/opsd", __dir__)
  COMMANDS = [%w[verify config], %w[verify plan], %w[verify lifecycle],
              %w[validate manifest], %w[render manifest], %w[export exit-pack]].freeze

  def setup
    @root = Dir.mktmpdir("opsd-arguments")
    @env = { "RUBY_BIN" => RbConfig.ruby, "OPSD_WORKSPACE_ROOT" => @root, "OPSD_MODULES_OFFLINE" => "1" }
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_missing_and_blank_paths_fail_on_stderr
    COMMANDS.each do |command|
      [[], [""], ["  "], ["--output", "unexpected"]].each do |args|
        assert_failure(*command, *args, message: "Usage: opsd #{command.join(' ')}")
      end
    end
    assert_empty Dir.children(@root)
  end

  def test_explicit_help_succeeds_without_files
    COMMANDS.each do |command|
      %w[--help -h].each do |flag|
        out, err, status = run_cli(*command, flag)
        assert status.success?, err
        assert_empty err
        assert_includes out, "Usage: opsd"
      end
    end
    assert_empty Dir.children(@root)
  end

  def test_unset_ci_plan_path_does_not_pass_verification
    script = 'unset PLAN_PATH; exec "$1" verify plan $PLAN_PATH'
    out, err, status = Open3.capture3(@env, "sh", "-c", script, "ci", CLI, chdir: @root)
    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "Usage: opsd verify plan"
  end

  def test_missing_output_value_cannot_consume_an_option_or_create_files
    write_workspace_fixtures(@root)
    File.write(File.join(@root, "demo.yaml"), YAML.dump(supported_manifest))
    with_opsd_env(@root) do
      before = Dir.children(@root).sort
      [%w[render manifest demo.yaml], %w[export exit-pack live]].each do |command|
        assert_failure(*command, message: "Missing required flag: --output")
        [[], [""], ["  "], ["--include-platform"], ["--output", "archive.tar.gz"]].each do |values|
          assert_failure(*command, "--output", *values, message: "Missing value for --output")
          assert_equal before, Dir.children(@root).sort
        end
      end
    end
  end

  private

  def run_cli(*args)
    Open3.capture3(@env, CLI, *args, chdir: @root)
  end

  def assert_failure(*args, message:)
    out, err, status = run_cli(*args)
    assert_equal 1, status.exitstatus, args.inspect
    assert_empty out, args.inspect
    assert_includes err, message, args.inspect
  end
end
