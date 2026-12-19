# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "pty"
require "timeout"
require "tmpdir"
require "yaml"

class CliProfilesTest < Minitest::Test
  CLI = File.expand_path("../bin/opsd", __dir__)
  MARKER = "synthetic-profile-marker"

  def setup
    @root = Dir.mktmpdir("opsd-profiles")
    @config = File.join(@root, ".opsd/config")
    @env = { "OPSD_WORKSPACE_ROOT" => @root, "OPSD_PROFILE" => nil, "RUBY_BIN" => RbConfig.ruby }
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_profile_commands_keep_values_private_and_preserve_blank_edits
    command("create", "\n#{MARKER}\nnyc1\n")
    command("edit", "\n\n\n")
    assert_equal MARKER, YAML.safe_load_file(@config).dig("profiles", "work", "token")
    out = command("show")
    assert_includes out, "token: [redacted]"
    assert_includes out, "region: nyc1"
    command("use")
    command("current")
    command("list")
    command("edit", "\n#{MARKER}-new\n\n")
    assert_equal "#{MARKER}-new", YAML.safe_load_file(@config).dig("profiles", "work", "token")
  end

  def test_override_and_workspace_selection_are_reported_separately
    command("create", "\n\nnyc1\n")
    command("create", "\n\nsfo3\n", name: "secondary")
    @env["OPSD_PROFILE"] = " work "
    [command("use", name: "secondary"), command("current")].each do |out|
      assert_includes out, "Current profile: work"
      assert_includes out, "OPSD_PROFILE"
      assert_includes out, "Saved profile: secondary"
      assert_includes out, "Region: nyc1"
    end
    assert_includes command("list"), "work (current)"
    assert_includes command("show", name: "secondary"), "Status: saved"
    @env["OPSD_PROFILE"] = "  "
    current = command("current")
    assert_includes current, "Current profile: secondary"
    assert_includes current, "Region: sfo3"
    refute_includes current, "OPSD_PROFILE"
  end

  def test_temporary_selection_does_not_create_a_saved_selection
    assert_includes command("list"), "No profiles configured"
    assert_includes command("current"), "No current profile selected"
    refute File.exist?(@config)
    command("create", "\n\ntor1\n")
    saved = File.binread(@config)
    assert_includes command("show"), "Status: available"
    @env["OPSD_PROFILE"] = "work"
    current = command("current")
    assert_includes current, "Saved profile: (none)"
    assert_includes current, "Region: tor1"
    @env["OPSD_PROFILE"] = nil
    assert_includes command("current"), "No current profile selected"
    assert_equal saved, File.binread(@config)
  end

  def test_missing_use_target_leaves_the_selected_profile_intact
    command("create", "\n\nnyc1\n")
    command("use")
    saved = File.binread(@config)
    out, err, status = Open3.capture3(@env, CLI, "config", "profile", "use", "typo")
    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "Available profiles: work"
    assert_equal saved, File.binread(@config)
    assert_includes command("current"), "Current profile: work"
    assert_includes command("use", name: "--help"), "Available profiles:"
    assert_equal saved, File.binread(@config)
  end

  def test_missing_override_fails_before_changes_and_help_still_works
    command("create", "\n\nnyc1\n")
    original = File.binread(@config)
    @env["OPSD_PROFILE"] = "missing"
    [%w[config profile current], %w[config profile use work],
     %w[init blueprint kubernetes-foundation demo.yaml --variant kubernetes]].each do |args|
      out, err, status = Open3.capture3(@env, CLI, *args, chdir: @root)
      refute status.success?
      assert_empty out
      assert_includes err, "missing"
      assert_includes err, "unset OPSD_PROFILE"
      assert_equal original, File.binread(@config)
      refute File.exist?(File.join(@root, "demo.yaml"))
    end
    assert_includes command("current", name: "--help"), "Usage:"
  end

  def test_profile_errors_do_not_dump_invalid_configuration
    command("create", "\n\n\n")
    refute_includes command("show"), "token:"
    ["!ruby/object:#{MARKER} {}", "profiles: {work: {region: {token: #{MARKER}}}}"].each do |config|
      File.write(@config, config)
      out, err, status = Open3.capture3(@env, CLI, "config", "profile", "show", "work")
      refute status.success?
      refute_includes out + err, MARKER
      assert_includes err, "Invalid profile"
    end
  end

  def test_interactive_token_input_is_not_echoed
    transcript = +""
    PTY.spawn(@env, CLI, "config", "profile", "create", "work") do |reader, writer, pid|
      Timeout.timeout(10) do
        [["Provider [digitalocean]: ", ""], ["API token: ", MARKER], ["Region [fra1]: ", "nyc1"]].each do |prompt, answer|
          transcript << reader.readpartial(1024) until transcript.end_with?(prompt)
          writer.puts answer
        end
        begin
          loop { transcript << reader.readpartial(1024) }
        rescue EOFError, Errno::EIO
          # A closed PTY reports EIO on Linux.
        end
        assert Process.wait2(pid).last.success?
      end
    end
    refute_includes transcript, MARKER
    assert_includes transcript, "nyc1"
    assert_equal MARKER, YAML.safe_load_file(@config).dig("profiles", "work", "token")
  end

  private

  def command(action, input = "", name: %w[current list].include?(action) ? nil : "work")
    args = Array(name)
    out, err, status = Open3.capture3(@env, CLI, "config", "profile", action, *args, stdin_data: input)
    refute_includes out + err, MARKER
    assert status.success?, err
    out
  end
end
