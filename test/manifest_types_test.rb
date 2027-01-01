# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/cli"
require_relative "support/cli_workspace"

class ManifestTypesTest < Minitest::Test
  include CliWorkspace

  def test_invalid_shapes_fail_consistently_before_catalog_lookup_or_render
    Dir.mktmpdir do |dir|
      write_workspace_fixtures(dir)
      with_opsd_env(dir) do
        source = File.join(dir, "bad.yaml")
        output = File.join(dir, "output")
        [[false, "root document"], [nil, "root document"], [[], "root document"],
         [{ "spec" => 1 }, "spec"], [supported_manifest.merge("metadata" => false), "metadata"]].each do |value, field|
          File.write(source, YAML.dump(value))
          [%W[validate manifest #{source}], %W[render manifest #{source} --output #{output}]].each do |args|
            _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { OPSd::CLI.run(args) }.status }
            assert_includes err, field
            refute File.exist?(output)
          end
        end
      end
    end
  end

  def test_collects_nested_string_errors_and_accepts_false_flags
    data = YAML.load_file(File.expand_path("../examples/kubernetes-environment.yaml", __dir__))
    OPSd::Manifest.new(data).validate!
    data["metadata"].merge!("environment" => 123, "tags" => [nil], "labels" => { "team" => [] })
    data["spec"]["compute_groups"].first["config"].merge!("node_pool_name" => true, "node_labels" => { "role" => 3 })
    data["spec"]["databases"] = [{ "id" => "db", "engine" => "postgres", "profile" => "small",
                                     "config" => { "database_name" => {}, "app_user_name" => false } }]
    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    paths = %w[metadata.environment metadata.tags[0] metadata.labels.team spec.compute_groups[0].config.node_pool_name
               spec.compute_groups[0].config.node_labels.role spec.databases[0].config.database_name
               spec.databases[0].config.app_user_name]
    assert_equal paths.sort, error.errors.map { |message| message.split.first }.sort
  end

  def test_workload_summary_uses_supported_resource_fallbacks
    cases = [
      [{ "compute_groups" => [{ "type" => "vm" }] }, "vm-service", "single"],
      [{ "compute_groups" => [{ "type" => "vm", "attach_to" => ["edge"] }] }, "vm-service", "load-balanced"],
      [{ "compute_groups" => [{ "type" => "service" }] }, "service", "platform-service"],
      [{ "compute_groups" => [{ "type" => "static-site" }] }, "static-site", "platform-service"],
      [{ "compute_groups" => [{ "type" => "cluster" }] }, "cluster-service", "cluster"],
      [{ "compute_groups" => [{ "type" => "custom" }] }, "custom", nil],
      [{ "nodes" => [{ "type" => "vm" }] }, "vm-service", "single"],
      [{ "compute_groups" => ["malformed"] }, nil, nil]
    ]

    cases.each do |resources, expected_kind, expected_topology|
      manifest = OPSd::Manifest.new({ "spec" => resources })
      if expected_kind.nil?
        assert_nil manifest.workload_kind, resources.inspect
      else
        assert_equal expected_kind, manifest.workload_kind, resources.inspect
      end
      if expected_topology.nil?
        assert_nil manifest.workload_topology, resources.inspect
      else
        assert_equal expected_topology, manifest.workload_topology, resources.inspect
      end
    end
  end

  def test_workload_profile_uses_storage_profile_for_spaces_and_compute_profile_otherwise
    spaces = OPSd::Manifest.new({ "spec" => {
      "origin" => { "family" => "spaces" },
      "object_storage" => [{ "profile" => "sfo3" }]
    } })
    compute = OPSd::Manifest.new({ "spec" => { "compute_groups" => [{ "profile" => "s-2vcpu-4gb" }] } })

    assert_equal "sfo3", spaces.workload_profile
    assert_equal "s-2vcpu-4gb", compute.workload_profile
  end
end
