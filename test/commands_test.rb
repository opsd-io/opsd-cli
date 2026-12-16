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
