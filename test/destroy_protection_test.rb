# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/cli"
require_relative "support/cli_workspace"

class DestroyProtectionTest < Minitest::Test
  include CliWorkspace

  ROOT = File.expand_path("..", __dir__)
  COMMIT = "a" * 40
  PROTECTED = { "prevent_destroy" => true }.freeze

  def setup
    @data = YAML.load_file(File.join(ROOT, "examples/kubernetes-environment.yaml"))
    @spec = @data.fetch("spec")
    @cluster = @spec.fetch("compute_groups").first
    @spec["databases"] = %w[postgres mysql].map do |engine|
      { "id" => engine, "engine" => engine, "profile" => "db-s-1vcpu-1gb" }
    end
    @manifest = OPSd::Manifest.new(@data)
  end

  def test_protection_is_selected_per_resource_and_keeps_module_labels
    @cluster["lifecycle"] = PROTECTED
    @spec["databases"].last["lifecycle"] = PROTECTED
    @manifest.validate!
    Dir.mktmpdir do |workspace|
      install_variants(workspace, %w[kubernetes managed-mysql managed-database])
      tf = render(workspace)
      assert_includes tf, 'module "kubernetes"'
      assert_includes tf, "modules/protected-v1/kubernetes"
      assert_includes tf, "modules/protected-v1/managed-mysql"
      assert_includes tf, "modules/managed-postgres"
      refute_includes tf, "protected-v1/managed-postgres"
    end
  end

  def test_omitted_and_false_are_identical_with_older_modules
    Dir.mktmpdir do |workspace|
      baseline = render(workspace)
      [@cluster, *@spec["databases"]].each { |entry| entry["lifecycle"] = { "prevent_destroy" => false } }
      @manifest.validate!
      assert_equal baseline, render(workspace)
      refute_includes baseline, "protected-v1"
    end
  end

  def test_remote_render_checks_the_git_tree_and_ignores_local_edits
    @spec["databases"].first["lifecycle"] = PROTECTED
    Dir.mktmpdir do |workspace|
      provider = File.join(workspace, "modules/digitalocean")
      FileUtils.mkdir_p(provider)
      # Temporary Git tree objects exercise the pinned lookup without a network or commit.
      git = lambda do |*args|
        output, status = Open3.capture2("git", "-C", provider, *args)
        assert status.success?
        output.strip
      end
      git.call("init", "--quiet")
      old_tree = git.call("write-tree")
      install_variants(workspace, %w[managed-postgres managed-database])
      git.call("add", "modules")
      tree = git.call("write-tree")
      FileUtils.rm_f(File.join(provider, "modules/protected-v1/managed-postgres/override.tf.json"))

      renderer = OPSd::Renderer.new(app_root: ROOT, workspace_root: workspace)
      output = File.join(workspace, "rendered")
      source = { repo: "https://example.invalid/modules.git", version: "main", commit: old_tree }
      assert_raises(OPSd::Manifest::ValidationError) { renderer.render(@manifest, output, module_source: source) }
      refute File.exist?(output)
      renderer.render(@manifest, output, module_source: source.merge(commit: tree))
      assert_includes File.read(File.join(output, "main.tf")), "modules/protected-v1/managed-postgres?ref=#{tree}"
    end
  end

  def test_missing_shared_database_variant_fails_before_output
    @spec["databases"].first["lifecycle"] = PROTECTED
    Dir.mktmpdir do |workspace|
      install_variants(workspace, %w[managed-postgres])
      error = assert_raises(OPSd::Manifest::ValidationError) { render(workspace) }
      assert_includes error.errors.first, "spec.databases[0].lifecycle.prevent_destroy"
      assert_includes error.errors.first, "protected-v1/managed-database"
      assert_empty Dir.glob(File.join(workspace, "out-*"))
    end
  end

  def test_disabled_or_malformed_override_cannot_advertise_protection
    @cluster["lifecycle"] = PROTECTED
    Dir.mktmpdir do |workspace|
      install_variants(workspace, %w[kubernetes])
      path = File.join(workspace, "modules/digitalocean/modules/protected-v1/kubernetes/override.tf.json")
      [File.read(path).sub("true", "false"), "broken", "null"].each do |content|
        File.write(path, content)
        assert_raises(OPSd::Manifest::ValidationError) { render(workspace) }
      end
    end
  end

  def test_unsupported_sections_and_secondary_cluster_do_not_silently_pass
    @spec["compute_groups"] << @cluster.merge("id" => "secondary", "lifecycle" => PROTECTED)
    %w[caches nodes load_balancers object_storage cdn_endpoints].each do |section|
      @spec[section] = [{ "id" => section, "lifecycle" => PROTECTED }]
    end
    @spec["databases"].first["engine"] = "other"
    @spec["databases"].first["lifecycle"] = PROTECTED
    errors = assert_raises(OPSd::Manifest::ValidationError) { @manifest.validate! }.errors
    %w[compute_groups[1] databases[0] nodes[0] caches[0] load_balancers[0] object_storage[0] cdn_endpoints[0]].each do |path|
      assert errors.any? { |error| error.start_with?("spec.#{path}.lifecycle.prevent_destroy") }, path
    end
  end

  def test_remove_preserves_protected_database
    @spec["databases"].first["lifecycle"] = PROTECTED
    editor = OPSd::ManifestEditor.new(@manifest)
    error = assert_raises(RuntimeError) { editor.remove("database", "postgres") }
    assert_includes error.message, "prevent_destroy"
    assert_equal %w[postgres mysql], @manifest.databases.map { |db| db["id"] }
  end

  def test_validate_and_render_check_the_locked_tree_and_pin_the_verified_commit
    @cluster["lifecycle"] = PROTECTED
    @spec["databases"] = []
    @spec["origin"]["modules"] = { "repo" => "https://example.invalid/modules.git", "version" => "main", "commit" => COMMIT }
    Dir.mktmpdir do |workspace|
      with_opsd_env(workspace) do
        provider = File.join(workspace, "modules/digitalocean")
        FileUtils.mkdir_p(File.join(provider, "blueprints"))
        File.write(File.join(provider, "opsd.yaml"), YAML.dump("profiles" => {}))
        path = File.join(workspace, "env.yaml")
        output = File.join(workspace, "output")
        File.write(path, YAML.dump(@data))
        pin_tree(workspace, provider)
        commands = [["validate", "manifest", path], ["render", "manifest", path, "--output", output]]
        commands.each do |args|
          _, stderr = capture_io { assert_equal 1, assert_raises(SystemExit) { OPSd::CLI.new(args.dup).run }.status }
          assert_includes stderr, "spec.compute_groups[0].lifecycle.prevent_destroy"
          refute File.exist?(output)
        end
        install_variants(workspace, %w[kubernetes])
        pin_tree(workspace, provider)
        commands.each { |args| capture_io { OPSd::CLI.new(args.dup).run } }
        assert YAML.load_file(File.join(workspace, "opsd.lock.yaml")).dig("provider_modules", "tree_sha256")
        tf = File.read(File.join(output, "main.tf"))
        assert_includes tf, "modules/protected-v1/kubernetes?ref=#{COMMIT}"
      end
    end
  end

  private

  def pin_tree(workspace, provider)
    catalog = OPSd::ModuleCatalog.new(workspace_root: workspace)
    pin = { "provider" => "digitalocean", "repo" => "https://example.invalid/modules.git",
            "version" => "main", "commit" => COMMIT, "tree_sha256" => catalog.send(:tree_digest, provider) }
    File.write(File.join(workspace, "opsd.lock.yaml"), YAML.dump("provider_modules" => pin))
  end

  def install_variants(workspace, names)
    names.each do |name|
      dir = File.join(workspace, "modules/digitalocean/modules/protected-v1", name)
      FileUtils.mkdir_p(dir)
      type, label = OPSd::DestroyProtection::RESOURCES.fetch(name)
      File.write(File.join(dir, "main.tf"), "# fixture\n")
      override = { "resource" => { type => { label => { "lifecycle" => PROTECTED } } } }
      File.write(File.join(dir, "override.tf.json"), JSON.generate(override))
    end
  end

  def render(workspace)
    output = File.join(workspace, "out-#{Dir.children(workspace).size}")
    OPSd::Renderer.new(app_root: ROOT, workspace_root: workspace).render(@manifest, output)
    File.read(File.join(output, "main.tf"))
  end
end
