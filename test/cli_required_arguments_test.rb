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

  def test_unknown_commands_and_targets_fail_before_loading_a_workspace
    out, err, status = run_cli("unknown")
    assert_equal 1, status.exitstatus
    assert_includes out + err, "Usage: opsd <command>"

    assert_failure("modules", "pull", message: "Unsupported modules action: pull")
    assert_failure("export", "bundle", message: "Unsupported export target: bundle")
    assert_failure("verify", "stack", message: "Unsupported verify target: stack")
    assert_failure("list", "regions", message: "Unsupported list topic: regions")
    assert_failure("describe", "provider", message: "Unsupported describe subject: provider")
    assert_failure("init", "project", message: "Unsupported init target: project")
    assert_empty Dir.children(@root)
  end

  def test_extra_arguments_cannot_modify_existing_inputs_or_outputs
    files = { "demo.yaml" => "original manifest\n", "archive.tar.gz" => "original archive\x00", "live/main.tf" => "# existing\n" }
    Dir.mkdir(File.join(@root, "live"))
    files.each { |name, content| File.binwrite(File.join(@root, name), content) }

    assert_failure(*%w[validate module demo.yaml extra], message: "Usage: opsd validate module")
    assert_failure(*%w[validate manifest demo.yaml --unknown], message: "Usage: opsd validate manifest")
    assert_failure(*%w[modules sync demo.yaml --unknown], message: "Usage: opsd modules sync")
    assert_failure(*%w[render manifest demo.yaml --output live extra], message: "Usage: opsd render manifest")
    assert_failure(*%w[export exit-pack live --output archive.tar.gz extra], message: "Usage: opsd export exit-pack")

    out, err, status = run_cli("diff", "live", "--manifest")
    assert_equal 2, status.exitstatus
    assert_empty out
    assert_includes err, "Usage: opsd diff"
    files.each { |name, content| assert_equal content, File.binread(File.join(@root, name)), name }
    assert_equal %w[archive.tar.gz demo.yaml live], Dir.children(@root).sort
    assert_equal ["main.tf"], Dir.children(File.join(@root, "live"))
  end

  def test_invalid_blueprint_options_fail_before_catalog_access
    assert_failure("list", "blueprints", "--all", message: "Unknown list blueprints option: --all")
    assert_failure("describe", "blueprint", "demo", "--wizard", message: "Unknown describe blueprint option: --wizard")
    %w[describe init].each do |command|
      assert_failure(command, "blueprint", "demo", "--variant", message: "Missing value for --variant")
      assert_failure(command, "blueprint", "demo", "--variant", "", message: "Missing value for --variant")
    end
    assert_failure(*%w[init blueprint demo demo.yaml --force], message: "Unknown init option: --force")
    assert_failure(*%w[init blueprint demo demo.yaml other.yaml], message: "Unexpected extra argument: other.yaml")
    assert_empty Dir.children(@root)
  end

  def test_invalid_blueprint_choices_and_noninteractive_overwrite_preserve_the_manifest
    write_blueprint_catalog
    output = File.join(@root, "demo.yaml")
    File.binwrite(output, "original\r\n")
    with_opsd_env(@root) do
      assert_failure("describe", "blueprint", "missing", message: "Unsupported blueprint: missing")
      out, err, status = run_cli("describe", "blueprint", "multi", "--variant", "absent")
      assert_equal 1, status.exitstatus
      assert_includes err, "Unsupported variant absent for blueprint multi"
      refute_includes out, "Next step:"

      cases = [
        [%w[missing], "Unsupported blueprint: missing"],
        [%w[empty], "Blueprint empty has no variants"],
        [%w[multi], "Blueprint multi requires --variant. Available variants: small, large"],
        [%w[multi --variant absent], "Unsupported variant absent for blueprint multi"],
        [%w[droplet-single], "Refusing to overwrite existing file: demo.yaml"]
      ]
      before = Dir.children(@root).sort
      cases.each do |args, message|
        assert_failure("init", "blueprint", *args, "demo.yaml", message: message)
        assert_equal "original\r\n", File.binread(output), args.inspect
        assert_equal before, Dir.children(@root).sort, args.inspect
      end
    end
  end

  private

  def write_blueprint_catalog
    write_workspace_fixtures(@root)
    provider = File.join(@root, "modules", "digitalocean")
    File.write(File.join(provider, "blueprints", "empty.yaml"), "id: empty\nvariants: []\n")
    File.write(File.join(provider, "blueprints", "multi.yaml"), <<~YAML)
      id: multi
      variants:
        - id: small
        - id: large
    YAML
    # Init checks the local provider revision before selecting a blueprint.
    system("git", "init", "-q", chdir: provider, exception: true)
    system("git", "add", ".", chdir: provider, exception: true)
    system("git", "-c", "user.name=Test", "-c", "user.email=test@example.test", "commit",
           "--no-gpg-sign", "-qm", "Fixture", chdir: provider, exception: true)
  end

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
