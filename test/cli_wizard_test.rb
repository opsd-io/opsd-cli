# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "pty"
require "timeout"
require "tmpdir"
require "yaml"

class CliWizardTest < Minitest::Test
  CLI = File.expand_path("../bin/opsd", __dir__)
  FIXTURE = File.expand_path("fixtures/modules-digitalocean-v0.3.0", __dir__)
  INIT = %w[init blueprint kubernetes-foundation demo.yaml --variant kubernetes --wizard].freeze

  def setup
    @root = Dir.mktmpdir("opsd-wizard")
    @env = { "OPSD_WORKSPACE_ROOT" => @root, "OPSD_MODULES_OFFLINE" => "1",
             "OPSD_PROFILE" => nil, "RUBY_BIN" => RbConfig.ruby }
    @output = File.join(@root, "demo.yaml")
    @config = File.join(@root, ".opsd/config")
    FileUtils.mkdir_p(File.dirname(@config))
    File.write(@config, YAML.dump("current_profile" => "east", "profiles" => {
      "east" => { "provider" => "digitalocean", "region" => "nyc1" },
      "west" => { "provider" => "digitalocean", "region" => "sfo3" }
    }))
    FileUtils.mkdir_p(File.join(@root, "modules"))
    FileUtils.cp_r(FIXTURE, File.join(@root, "modules/digitalocean"))
    fields("region")
    # Initialization validates the local module's full Git revision.
    provider = File.join(@root, "modules/digitalocean")
    system("git", "init", "-q", chdir: provider, exception: true)
    system("git", "add", ".", chdir: provider, exception: true)
    system("git", "-c", "user.name=Test", "-c", "user.email=test@example.test", "commit",
           "--no-gpg-sign", "-qm", "Fixture", chdir: provider, exception: true)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_enter_accepts_profile_and_numeric_defaults
    fields("project_name", "region", "replicas")
    log = wizard("demo", "", "")
    assert_includes log, "Current: nyc1"
    assert_includes log, "Created manifest: demo.yaml"
    data = YAML.safe_load_file(@output)
    assert_equal "demo", data.dig("metadata", "name")
    assert_equal "demo", data.dig("spec", "defaults", "project")
    assert_equal 1, data.dig("spec", "compute_groups", 0, "replicas")
    assert_equal "nyc1", data.dig("metadata", "region")
  end

  def test_override_supplies_default_without_changing_workspace_selection
    saved = File.binread(@config)
    @env["OPSD_PROFILE"] = "west"
    assert_includes wizard(""), "Current: sfo3"
    assert_equal "sfo3", YAML.safe_load_file(@output).dig("metadata", "region")
    assert_equal saved, File.binread(@config)
  end

  def test_explicit_region_survives_profile_switch_and_render
    @env["OPSD_PROFILE"] = "west"
    assert_includes wizard("ams3"), "Current: sfo3"
    assert_equal "ams3", YAML.safe_load_file(@output).dig("metadata", "region")
    @env["OPSD_PROFILE"] = nil
    out, err, status = Open3.capture3(@env, CLI, "render", "manifest", "demo.yaml", "--output", "live", chdir: @root)
    assert status.success?, out + err
    assert_match(/^region\s+= "ams3"$/, File.read(File.join(@root, "live/opsd.auto.tfvars")))
  end

  def test_additional_region_is_explicit_in_both_wizards_and_on_reuse
    command = [CLI, "config", "profile", "create", "new"]
    @env["OPSD_DIGITALOCEAN_EXTRA_REGIONS"] = nil
    _out, error, status = Open3.capture3(@env, *command, stdin_data: "digitalocean\nxyz1\n")
    refute status.success?
    assert_includes error, "Choose a listed region"
    @env["OPSD_DIGITALOCEAN_EXTRA_REGIONS"] = "xyz1"
    out, error, status = Open3.capture3(@env, *command, stdin_data: "digitalocean\nxyz1\n")
    assert status.success?, out + error
    @env["OPSD_PROFILE"] = "new"
    assert_includes wizard(""), "Current: xyz1"
    assert_equal "xyz1", YAML.safe_load_file(@output).dig("metadata", "region")

    @env["OPSD_DIGITALOCEAN_EXTRA_REGIONS"] = nil
    before = File.binread(@config)
    _out, error, status = Open3.capture3(@env, CLI, "config", "profile", "edit", "new", stdin_data: "\n\n")
    refute status.success?
    assert_includes error, "Choose a listed region"
    assert_equal before, File.binread(@config)
    args = %w[init blueprint kubernetes-foundation other.yaml --variant kubernetes]
    out, error, status = Open3.capture3(@env, CLI, *args, chdir: @root)
    refute status.success?
    assert_includes out + error, "metadata.region"
    refute File.exist?(File.join(@root, "other.yaml"))
  end

  def test_invalid_extra_region_list_does_not_echo_input_or_write_a_profile
    @env["OPSD_DIGITALOCEAN_EXTRA_REGIONS"] = "xyz1,synthetic-marker"
    before = File.binread(@config)
    out, error, status = Open3.capture3(@env, CLI, "config", "profile", "create", "new", stdin_data: "\n\n")
    refute status.success?
    assert_includes error, "OPSD_DIGITALOCEAN_EXTRA_REGIONS"
    refute_includes out + error, "synthetic-marker"
    assert_equal before, File.binread(@config)
  end

  def test_invalid_input_leaves_no_file_and_command_can_be_retried
    fields("region", "replicas")
    assert_includes wizard("bad", exit_code: 1), "Invalid choice for Region"
    refute File.exist?(@output)
    assert_includes wizard("", "many", exit_code: 1), "Invalid integer"
    refute File.exist?(@output)
    assert_includes wizard("", "0", exit_code: 1), "must be at least 1"
    refute File.exist?(@output)
    wizard("tor1", "1")
    assert_equal "tor1", YAML.safe_load_file(@output).dig("metadata", "region")
  end

  def test_conditional_questions_follow_boolean_answers
    fields("dns_enabled", "dns_domain")
    assert_includes wizard("maybe", exit_code: 1), "Invalid boolean"
    refute File.exist?(@output)
    refute_includes wizard(""), "Primary domain"
    assert_equal false, YAML.safe_load_file(@output).dig("spec", "compute_groups", 0, "exposure", "dns", "enabled")
    assert_includes wizard("y", "yes", "example.test"), "Primary domain"
    data = YAML.safe_load_file(@output)
    assert_equal "example.test", data.dig("spec", "defaults", "dns_zone")
    assert_equal "example.test", data.dig("spec", "compute_groups", 0, "exposure", "dns", "domain")
  end

  def test_declined_overwrite_preserves_file
    File.binwrite(@output, "original\r\n")
    assert_includes wizard("", exit_code: 1), "Refusing to overwrite"
    assert_equal "original\r\n", File.binread(@output)
  end

  def test_eof_does_not_accept_a_default
    assert_includes wizard(:eof, exit_code: 1), "Wizard cancelled"
    refute File.exist?(@output)
  end

  def test_invalid_doks_project_name_preserves_the_original_file
    fields("project_name")
    File.binwrite(@output, "original\n")
    assert_includes wizard("y", 'Acme "Production"', exit_code: 1), "metadata.name"
    assert_equal "original\n", File.binread(@output)
  end

  def test_eof_after_confirming_overwrite_preserves_file
    fields("project_name", "region")
    File.binwrite(@output, "original\r\n")
    assert_includes wizard("y", "new-name", :eof, exit_code: 1), "Wizard cancelled"
    assert_equal "original\r\n", File.binread(@output)
  end

  def test_piped_input_cannot_run_interactive_wizard
    args = INIT.map { |arg| arg == "demo.yaml" ? "nested/demo.yaml" : arg }
    out, err, status = Open3.capture3(@env, CLI, *args, stdin_data: "ams3\n", chdir: @root)
    assert_equal 1, status.exitstatus
    assert_includes out + err, "requires an interactive terminal"
    refute File.exist?(File.join(@root, "nested"))
  end

  private

  # The pinned provider has no wizard. Only the temporary copy gets field IDs.
  def fields(*ids)
    path = File.join(@root, "modules/digitalocean/blueprints/kubernetes-foundation.yaml")
    data = YAML.safe_load_file(path)
    data.fetch("variants").first["wizard"] = { "fields" => ids }
    File.write(path, YAML.dump(data))
  end

  def wizard(*answers, exit_code: 0)
    transcript = +""
    PTY.spawn(@env, CLI, *INIT, chdir: @root) do |reader, writer, pid|
      Timeout.timeout(10) do
        begin
          loop do
            transcript << reader.readpartial(1024)
            next unless transcript.end_with?("> ", "Overwrite? [y/N] ")

            refute_empty answers, transcript
            answer = answers.shift
            answer == :eof ? writer.write("\x04") : writer.puts(answer)
          end
        rescue EOFError, Errno::EIO
          # Linux reports EIO when the slave closes.
        end
        status = Process.wait2(pid).last
        assert_equal exit_code, status.exitstatus, transcript
        assert_empty answers, transcript
      end
    end
    transcript
  end
end
