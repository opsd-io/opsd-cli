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

  def command(action, input = "")
    args = %w[current list].include?(action) ? [] : ["work"]
    out, err, status = Open3.capture3(@env, CLI, "config", "profile", action, *args, stdin_data: input)
    refute_includes out + err, MARKER
    assert status.success?, err
    out
  end
end
