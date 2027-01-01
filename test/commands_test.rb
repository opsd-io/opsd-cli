# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require "opsd/cli"
require "opsd/mcp_tool_catalog"

class CommandsTest < Minitest::Test
  def test_command_surfaces_agree_without_expanding_mcp_access
    tools = OPSd::McpToolCatalog.new(app_root: ".", workspace_root: ".").tools
    assert_equal 15, tools.size
    refute_includes tools.map { |tool| tool["name"] }, "diff"
    tools.each do |tool|
      path = tool.fetch("cli").join(" ")
      args = tool.fetch("arguments").reject { |arg| arg["name"] == "confirmed" }
      assert_equal OPSd::Commands::DEFINITIONS.fetch(path).map(&:last), args
    end
    scripts = %w[bash zsh fish].to_h { |name| [name, OPSd::ShellCompletion.new.script(name)] }
    %w[validate render modules diff bootstrap].each do |root|
      help, = capture_io { OPSd::CLI.run(["help", root]) }
      path = [root, OPSd::Commands.subjects(root).first].compact.join(" ")
      OPSd::Commands.flags(path).each do |flag|
        assert_includes help, flag
        scripts.each do |name, script|
          assert_includes script, name == "fish" ? "-l #{flag.delete_prefix('--')}" : flag
        end
      end
    end
    scripts.each_value { |script| assert_includes script, "_opsd_profiles" }
    assert_equal OPSd::Commands::ROOTS.uniq, OPSd::Commands::ROOTS
    assert_equal %w[list blueprints], OPSd::Commands::ALIASES.fetch("blueprints")
  end

  def test_dispatch_preserves_aliases_help_and_unknown_command_exit_status
    cli = File.expand_path("../bin/opsd", __dir__)
    { "-v" => OPSd::VERSION, "--version" => OPSd::VERSION }.each do |command, expected|
      output, error, status = Open3.capture3({ "RUBY_BIN" => RbConfig.ruby }, cli, command)
      assert status.success?, error
      assert_includes output, expected
    end

    output, error, status = Open3.capture3({ "RUBY_BIN" => RbConfig.ruby }, cli, "help", "not-a-command")
    assert status.success?, error
    assert_includes output, "Usage: opsd <command>"

    {
      ["help", "completion", "install"] => "Usage: opsd completion install",
      ["help", "config", "profile", "use"] => "Usage: opsd config profile use",
      ["help", "config", "profile", "current"] => "Usage: opsd config profile current"
    }.each do |args, expected|
      output, error, status = Open3.capture3({ "RUBY_BIN" => RbConfig.ruby }, cli, *args)
      assert status.success?, error
      assert_includes output, expected
    end

    output, _error, status = Open3.capture3({ "RUBY_BIN" => RbConfig.ruby }, cli, "not-a-command")
    assert_equal 1, status.exitstatus
    assert_includes output, "Usage: opsd <command>"
  end

  def test_verification_failures_without_input_paths_use_clear_headings_and_exit_one
    cases = [
      [OPSd::ConfigVerifier::VerificationError.new([], manifest_path: nil), "Config verification failed"],
      [OPSd::PlanVerifier::VerificationError.new([], plan_path: nil), "Plan verification failed"],
      [OPSd::LifecycleVerifier::VerificationError.new([], lifecycle_path: nil), "Lifecycle verification failed"]
    ]

    cases.each do |error, heading|
      cli = OPSd::CLI.new([])
      cli.define_singleton_method(:dispatch_command) { |_command| raise error }
      _output, stderr = capture_io do
        status = assert_raises(SystemExit) { cli.run }
        assert_equal 1, status.status
      end

      assert_includes stderr, heading
      refute_includes stderr, "nil"
    end
  end

  def test_review_help_matches_the_reference_and_explains_local_exit_codes
    reference = File.read(File.expand_path("../docs/reference/commands.md", __dir__))
    {
      "add" => ["opsd add database postgres demo.yaml --id primary-db",
                "opsd add object-storage demo.yaml --id assets-main"],
      "verify" => ["opsd verify config demo.yaml", "opsd verify plan review.json",
                   "opsd verify lifecycle snapshot.json"],
      "diff" => ["opsd diff live --manifest demo.yaml"],
      "export" => ["opsd export exit-pack live --output handoff.tar.gz"]
    }.each do |command, examples|
      help, = capture_io { OPSd::CLI.run(["help", command]) }
      examples.each do |example|
        assert_includes help, example
        assert_includes reference, example
      end
    end

    help, = capture_io { OPSd::CLI.run(%w[diff --help]) }
    assert_equal %w[0 1 2], help.scan(/^\s+([012])\s+/).flatten
    %w[.opsd-managed.json opsd.lock.yaml .terraform.lock.hcl].each { |name| assert_includes help, name }
  end

  def test_bash_nested_targets_flags_and_output_paths
    script = OPSd::ShellCompletion.new.script("bash")
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "test dir"))
      out, err, status = Open3.capture3("bash", chdir: dir, stdin_data: script + <<~'BASH')
        COMP_WORDS=(opsd bootstrap --con); COMP_CWORD=2; _opsd
        printf '%s\n' "${COMPREPLY[@]}"
        COMP_WORDS=(opsd validate mo); COMP_CWORD=2; _opsd
        printf '%s\n' "${COMPREPLY[@]}"
        COMP_WORDS=(opsd render manifest demo.yaml --in); COMP_CWORD=4; _opsd
        printf '%s\n' "${COMPREPLY[@]}"
        COMP_WORDS=(opsd render manifest demo.yaml --output test); COMP_CWORD=5; _opsd
        printf '%s\n' "${COMPREPLY[@]}"
      BASH
      assert status.success?, err
      assert_equal ["--context", "module", "--include-platform", "test dir"], out.lines.map(&:chomp)
    end
  end
end
