# frozen_string_literal: true

require "fileutils"
require "io/console"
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

  def test_deployment_help_follows_save_and_never_imports_a_token
    @env["TF_VAR_digitalocean_token"] = MARKER
    out = command("create", "\nnyc1\n")
    refute_includes out, "[Y/n]"
    refute_includes out, "API token: "
    assert_includes out, "OpenTofu or Terraform"
    assert_includes out, "TF_VAR_digitalocean_token"
    assert_includes out, "protected secret DIGITALOCEAN_TOKEN to TF_VAR_digitalocean_token"
    assert_operator out.index("Profile created"), :<, out.index("TF_VAR_digitalocean_token")
    assert_equal({ "provider" => "digitalocean", "region" => "nyc1" }, YAML.safe_load_file(@config).dig("profiles", "work"))
    assert_includes command("edit", "\n\n"), "TF_VAR_digitalocean_token"
    assert_includes command("configure", "\n\n"), "TF_VAR_digitalocean_token"
    refute_includes File.read(@config), MARKER
    assert_includes command("show"), "region: nyc1"
  end

  def test_two_defaults_do_not_wait_for_a_third_line_on_an_open_pipe
    Open3.popen2e(@env, CLI, "config", "profile", "create", "work") do |input, output, child|
      input.write("\n\n")
      # Drain the deployment instructions while stdin stays open. A small
      # stdout pipe can otherwise block the CLI before it exits.
      transcript = Timeout.timeout(5) { output.read }
      assert child.value.success?, transcript
    end
    assert_includes command("show"), "region: fra1"
  end

  def test_old_ci_input_accepts_an_empty_token_line
    command("create", "digitalocean\n\nsfo3\n")
    assert_equal({ "provider" => "digitalocean", "region" => "sfo3" }, YAML.safe_load_file(@config).dig("profiles", "work"))
  end

  def test_delayed_legacy_region_reaches_profile_and_new_manifest
    Open3.popen2e(@env, CLI, "config", "profile", "create", "work") do |input, output, child|
      input.write("digitalocean\n\n")
      input.flush
      refute child.join(0.5), "Profile saved before the legacy region arrived"
      input.puts "nyc1"
      input.close
      transcript = Timeout.timeout(10) { output.read }
      assert child.value.success?, transcript
      refute_includes transcript, "API token: "
    end
    command("use")
    assert_includes command("current"), "Region: nyc1"
    provider = File.join(@root, "modules/digitalocean")
    FileUtils.mkdir_p(File.dirname(provider))
    FileUtils.cp_r(File.join(__dir__, "fixtures/modules-digitalocean-v0.3.0"), provider)
    [["init", "-q"], ["add", "."], ["-c", "user.name=Test", "-c", "user.email=test@example.com",
                                   "commit", "-qm", "Fixture"]].each do |args|
      assert system("git", "-C", provider, *args)
    end
    out, status = Open3.capture2e(@env, CLI, "init", "blueprint", "kubernetes-foundation",
                                  "demo.yaml", "--variant", "kubernetes", chdir: @root)
    assert status.success?, out
    assert_equal "nyc1", YAML.safe_load_file(File.join(@root, "demo.yaml")).dig("metadata", "region")
  end

  def test_explicit_provider_and_eof_keep_the_default
    command("create", "digitalocean\n\n")
    assert_includes command("show"), "region: fra1"
    command("edit", "digitalocean\nnyc1\n")
    command("edit", "digitalocean\n")
    assert_includes command("show"), "region: nyc1"
  end

  def test_local_plan_example_passes_the_token_only_to_the_child
    snippet = command("create", "\nfra1\n")[/^\(\n.*?^\)$/m]
    refute_nil snippet
    # Only the isolated fake executable can be found on this PATH.
    plan = File.join(@root, "tofu")
    File.write(plan, <<~SH)
      #!/bin/sh
      echo plan-invoked
      test "$*" = "plan -input=false" && test "$TF_VAR_digitalocean_token" = "#{MARKER}"
    SH
    File.chmod(0o700, plan)
    env = { "HOME" => @root, "PATH" => @root }
    script = snippet + <<~'SH'

      result=$?
      test -z "${TF_VAR_digitalocean_token+x}" || exit 99
      exit "$result"
    SH
    [MARKER, ""].each do |answer|
      transcript = +""
      PTY.spawn(env, "/bin/bash", "--noprofile", "--norc", "-c", script, unsetenv_others: true) do |reader, writer, pid|
        Timeout.timeout(10) do
          transcript << reader.readpartial(1024) until transcript.include?("token (hidden)")
          Thread.pass while reader.echo?
          writer.puts answer
          begin
            loop { transcript << reader.readpartial(1024) }
          rescue EOFError, Errno::EIO
            # A closed PTY reports EIO on Linux.
          end
          assert_equal(answer.empty? ? 1 : 0, Process.wait2(pid).last.exitstatus)
        end
      end
      refute_includes transcript, MARKER
      assert_equal !answer.empty?, transcript.include?("plan-invoked")
    end
  end

  def test_old_piped_token_is_rejected_without_disclosure_or_partial_changes
    %w[create configure edit].each do |action|
      command("create", "\nnyc1\n") if action == "edit"
      before = File.binread(@config) if File.exist?(@config)
      out, err, status = Open3.capture3(@env, CLI, "config", "profile", action, "work",
                                        stdin_data: "digitalocean\n#{MARKER}\nfra1\n")
      refute status.success?
      refute_includes out + err, MARKER
      assert_includes err, "Choose a listed region"
      before ? assert_equal(before, File.binread(@config)) : refute(File.exist?(@config))
    end
  end

  def test_legacy_token_is_redacted_and_can_be_explicitly_removed
    command("create", "\nnyc1\n")
    command("use")
    config = YAML.safe_load_file(@config)
    config["profiles"]["work"]["token"] = MARKER
    File.write(@config, YAML.dump(config))
    assert_includes command("show"), "token: [redacted]"
    assert_includes command("edit", "\n\n"), "remove-token"
    command("current")
    command("list")
    assert_equal config, YAML.safe_load_file(@config)
    command("remove-token")
    config["profiles"]["work"].delete("token")
    assert_equal config, YAML.safe_load_file(@config)
    assert_includes command("remove-token"), "No saved token"
    refute_includes command("show"), "token:"
  end

  def test_override_and_workspace_selection_are_reported_separately
    command("create", "\nnyc1\n")
    command("create", "\nsfo3\n", name: "secondary")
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
    command("create", "\ntor1\n")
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
    command("create", "\nnyc1\n")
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
    command("create", "\nnyc1\n")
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

  def test_interactive_profile_finishes_after_provider_and_region
    transcript = +""
    PTY.spawn(@env, CLI, "config", "profile", "create", "work") do |reader, writer, pid|
      Timeout.timeout(10) do
        [["Provider [digitalocean]: ", ""], ["Region [fra1]: ", "nyc1"]].each do |prompt, answer|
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
    refute_includes transcript, "[Y/n]"
    assert_operator transcript.index("Profile created"), :<, transcript.index("TF_VAR_digitalocean_token")
    assert_includes command("show"), "region: nyc1"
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
