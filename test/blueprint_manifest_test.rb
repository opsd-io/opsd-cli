# frozen_string_literal: true

require "minitest/autorun"
require "opsd/blueprint_manifest"

class BlueprintManifestTest < Minitest::Test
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
