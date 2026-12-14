# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/cli"
require_relative "support/cli_workspace"

class CliMutationsTest < Minitest::Test
  include CliWorkspace

  def test_add_and_remove_preserve_unrelated_resources_and_clean_up_references
    with_manifest do |path|
      run_command("add", "database", "postgres", path)
      run_command("add", "cache", "valkey", path)
      run_command("add", "object-storage", path)
      run_command("add", "cdn-endpoint", path, "--origin", "assets-main", "--domain", "example.org")
      run_command("add", "compute-group", path, "--id", "worker", "--role", "worker", "--type", "vm",
                  "--profile", "s-1vcpu-1gb", "--link", "db-main", "--link", "db-main", "--link", "cache-main")
      spec = YAML.load_file(path).fetch("spec")
      assert_equal %w[db-main cache-main], spec["compute_groups"].last["links"]
      assert_equal "assets", spec["cdn_endpoints"].first.dig("dns", "record")

      run_command("remove", "database", path, "db-main")
      run_command("remove", "object-storage", path, "assets-main")
      spec = YAML.load_file(path).fetch("spec")
      assert_empty spec["databases"]
      assert_empty spec["object_storage"]
      assert_empty spec["cdn_endpoints"]
      assert_equal ["cache-main"], spec["compute_groups"].last["links"]
      assert_equal "cache-main", spec["caches"].first["id"]
    end
  end

  def test_attach_is_idempotent_and_removal_cleans_up_attachments
    with_manifest do |path|
      run_command("add", "load-balancer", path, "--id", "web", "--visibility", "public",
                  "--port", "80", "--target-port", "8080")
      attach = ["attach", "compute-group", path, "primary", "--to", "web"]
      2.times { run_command(*attach) }
      assert_equal ["web"], YAML.load_file(path).dig("spec", "compute_groups", 0, "attach_to")
      run_command("detach", "compute-group", path, "primary", "--from", "web")
      refute YAML.load_file(path).dig("spec", "compute_groups", 0).key?("attach_to")
      run_command(*attach)
      run_command("remove", "load-balancer", path, "web")
      refute YAML.load_file(path).dig("spec", "compute_groups", 0).key?("attach_to")
    end
  end

  def test_scale_changes_only_the_requested_field
    with_manifest do |path|
      stdout = run_command("scale", "compute-group", path, "primary", "--replicas", "3")
      assert_includes stdout, "Scaled compute group: primary -> 3 replicas"
      expected = supported_manifest
      expected["spec"]["compute_groups"].first["replicas"] = 3
      assert_equal expected, YAML.load_file(path)
    end
  end

  def test_invalid_changes_never_rewrite_the_file
    with_manifest do |path|
      original = File.binread(path)
      [
        ["resize", "compute-group", path, "primary", "--profile", "unsupported"],
        ["add", "cache", "postgres", path],
        ["add", "cdn-endpoint", path, "--origin", "absent"],
        ["scale", "compute-group", path, "primary", "--replicas", "invalid"],
        ["remove", "database", path, "absent"],
        ["attach", "compute-group", path, "primary", "--to", "absent"]
      ].each do |argv|
        _, stderr = capture_io { assert_equal 1, assert_raises(SystemExit) { OPSd::CLI.run(argv) }.status }
        refute_empty stderr
        assert_equal original, File.binread(path)
      end
    end
  end

  def test_capability_violation_leaves_valid_input_untouched
    with_manifest do |path|
      blueprint = File.join(File.dirname(path), "modules/digitalocean/blueprints/droplet-single.yaml")
      data = YAML.load_file(blueprint)
      data["variants"].first["capabilities"] = { "editable" => { "caches" => { "add" => false } } }
      File.write(blueprint, YAML.dump(data))
      original = File.binread(path)

      _, stderr = capture_io do
        assert_raises(SystemExit) { OPSd::CLI.run(["add", "cache", "valkey", path]) }
      end
      assert_includes stderr, "capability violation"
      assert_equal original, File.binread(path)
    end
  end

  private

  def run_command(*args)
    stdout, stderr = capture_io { OPSd::CLI.run(args) }
    assert_empty stderr
    stdout
  end

  def with_manifest
    Dir.mktmpdir("opsd-mutations") do |workspace|
      write_workspace_fixtures(workspace)
      path = File.join(workspace, "manifest.yaml")
      File.write(path, YAML.dump(supported_manifest))
      with_opsd_env(workspace) { yield path }
    end
  end
end
