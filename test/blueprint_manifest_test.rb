# frozen_string_literal: true

require "minitest/autorun"
require "opsd/blueprint_manifest"
require "opsd/blueprint_wizard"

class BlueprintManifestTest < Minitest::Test
  def test_wizard_keeps_profile_region_unless_the_user_selects_another
    wizard = OPSd::BlueprintWizard.new
    variant = { "wizard" => { "fields" => ["region"] } }
    wizard.stub(:ensure_interactive_wizard!, nil) do
      { "\n" => "tor1", "ams3\n" => "ams3" }.each do |input, expected|
        manifest = { "metadata" => { "region" => "tor1" } }
        $stdin.stub(:gets, input) do
          out, = capture_io { wizard.run(manifest, variant) }
          assert_includes out, "Current: tor1"
          assert_equal expected, manifest.dig("metadata", "region")
        end
      end
    end
  end

  def test_wizard_writes_nested_fields_without_consuming_the_catalog_paths
    wizard = OPSd::BlueprintWizard.new
    variant = { "wizard" => { "fields" => %w[project_name region replicas] } }
    wizard.stub(:ensure_interactive_wizard!, nil) do
      %w[nyc1 ams3].each do |region|
        data = {}
        answers = ["demo\n", "#{region}\n", "2\n"]
        $stdin.stub(:gets, -> { answers.shift }) do
          capture_io { wizard.run(data, variant) }
        end
        assert_equal "demo", data.dig("metadata", "name")
        assert_equal "demo", data.dig("spec", "defaults", "project")
        assert_equal region, data.dig("metadata", "region")
        assert_equal 2, data.dig("spec", "compute_groups", 0, "replicas")
      end
    end
  end

  def test_build_sets_droplet_defaults_without_mutating_the_catalog
    fragment = {
      "compute_groups" => [{ "port" => 8080, "exposure" => { "domain" => "example.org" } }],
      "nodes" => [
        { "role" => "bastion", "exposure" => { "public" => true } },
        { "role" => "worker", "exposure" => { "public" => false } },
        { "role" => "custom", "security" => { "egress" => { "preset" => "dns_only" } } }
      ]
    }
    variant = { "id" => "vm", "family" => "droplet", "stack" => "demo", "manifest" => fragment }
    resolution = { repo: "local-workspace", version: "local-workspace", commit: "a" * 40 }
    original = Marshal.dump(variant)
    data = OPSd::BlueprintManifest.new.build({ id: "demo" }, variant, provider: "digitalocean", resolution:)
    spec = data.fetch("spec")

    assert_equal "demo-vm", data.dig("metadata", "name")
    assert_equal "example.org", spec.dig("defaults", "dns_zone")
    assert_equal resolution[:commit], spec.dig("origin", "modules", "commit")
    assert_equal [8080], spec.dig("compute_groups", 0, "exposure", "ports")
    assert_equal [22], spec.dig("nodes", 0, "exposure", "ports")
    assert_nil spec.dig("nodes", 1, "exposure", "ports")
    assert_equal %w[web open dns_only], spec["nodes"].map { |node| node.dig("security", "egress", "preset") }
    assert_equal original, Marshal.dump(variant)
  end
end
