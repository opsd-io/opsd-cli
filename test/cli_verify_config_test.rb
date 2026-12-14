# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"
require "yaml"
require "minitest/autorun"
require "opsd/cli"
require_relative "support/cli_workspace"

class CliVerifyConfigTest < Minitest::Test
  include CliWorkspace

  def test_verify_config_passes_for_supported_manifest
    Dir.mktmpdir("opsd-verify") do |workspace|
      manifest_path = File.join(workspace, "manifest.yaml")
      write_workspace_fixtures(workspace)
      File.write(manifest_path, YAML.dump(supported_manifest))

      stdout, = capture_io do
        with_opsd_env(workspace) do
          OPSd::CLI.new(["verify", "config", manifest_path]).run
        end
      end

      assert_includes stdout, "Config is valid: #{manifest_path}"
      assert_includes stdout, "Provider: digitalocean"
      assert_includes stdout, "Blueprint: droplet-single"
      assert_includes stdout, "Variant: vm"
      assert_includes stdout, "Next step:"
      assert_includes stdout, "opsd render manifest #{manifest_path} --output <directory>"
      refute_includes stdout, "Blocking findings:"
      refute_includes stdout, "Warnings:"
    end
  end

  def test_verify_config_reports_warnings_for_public_exposure
    Dir.mktmpdir("opsd-verify") do |workspace|
      manifest_path = File.join(workspace, "manifest.yaml")
      write_workspace_fixtures(workspace)
      File.write(manifest_path, YAML.dump(public_manifest))

      stdout, = capture_io do
        with_opsd_env(workspace) do
          OPSd::CLI.new(["verify", "config", manifest_path]).run
        end
      end

      assert_includes stdout, "Config is valid: #{manifest_path}"
      assert_includes stdout, "Warnings:"
      assert_includes stdout, "[OPSD-COST-001]"
      assert_includes stdout, "[OPSD-REL-001]"
    end
  end

  def test_verify_config_reports_doks_control_plane_firewall_findings
    manifest = supported_manifest
    manifest["spec"]["origin"].merge!(
      "blueprint" => "kubernetes-basic",
      "variant" => "default",
      "family" => "kubernetes",
      "stack" => "kubernetes-basic"
    )
    manifest["spec"]["layers"] = {
      "infrastructure" => {
        "enabled" => true,
        "components" => {
          "bastion" => {
            "enabled" => false,
            "values" => {}
          }
        }
      }
    }
    instance = OPSd::Manifest.new(manifest)
    verifier = OPSd::ConfigVerifier.new(
      contract_store: OPSd::ContractStore.new(app_root: File.expand_path("..", __dir__)),
      template_store: nil
    )

    findings = verifier.send(:control_plane_firewall_warnings, instance)

    assert_equal ["OPSD-SEC-002"], findings.map(&:code)
    assert findings.all? { |finding| finding.severity == "warning" }

    instance.data["spec"]["layers"]["infrastructure"]["components"]["bastion"]["values"] = {
      "control_plane_cidrs" => ["0.0.0.0/0"]
    }
    findings = verifier.send(:control_plane_firewall_warnings, instance)

    assert_equal ["OPSD-SEC-003"], findings.map(&:code)
  end

  def test_verify_config_reports_blocking_findings_for_unsupported_path
    Dir.mktmpdir("opsd-verify") do |workspace|
      manifest_path = File.join(workspace, "manifest.yaml")
      write_workspace_fixtures(workspace)
      File.write(manifest_path, YAML.dump(unsupported_manifest))

      stdout, stderr = capture_io do
        error = assert_raises(SystemExit) do
          with_opsd_env(workspace) do
            OPSd::CLI.new(["verify", "config", manifest_path]).run
          end
        end

        assert_equal 1, error.status
      end

      combined = stdout + stderr
      assert_includes combined, "Config verification failed: #{manifest_path}"
      assert_includes combined, "Blocking findings:"
      assert_includes combined, "[OPSD-CONTRACT-PATH]"
    end
  end

  private

  def public_manifest
    data = supported_manifest
    data["spec"]["compute_groups"][0]["replicas"] = 1
    data["spec"]["load_balancers"] = [
      {
        "id" => "web-public",
        "visibility" => "public",
        "protocol" => "http",
        "port" => 80,
        "target_port" => 8080
      }
    ]
    data
  end

  def unsupported_manifest
    data = supported_manifest
    data["spec"]["origin"]["blueprint"] = "unknown-blueprint"
    data["spec"]["origin"]["variant"] = "vm"
    data
  end
end
