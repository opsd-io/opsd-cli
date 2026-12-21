# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "minitest/autorun"
require_relative "support/cached_checkout"
require "opsd/contract_store"
require "opsd/template_store"

class TemplateStoreTest < Minitest::Test
  include CachedCheckout

  def test_kubernetes_template_uses_ordered_layer_contract
    Dir.mktmpdir("opsd-template-store") do |workspace|
      FileUtils.mkdir_p(File.join(workspace, "modules", "digitalocean", "blueprints"))
      store = OPSd::TemplateStore.new(app_root: File.expand_path("..", __dir__), workspace_root: workspace)

      manifest = YAML.safe_load(store.render_family_template("kubernetes"))

      assert_equal(
        {
          "bootstrap" => { "enabled" => true },
          "infrastructure" => { "enabled" => true },
          "monitoring" => { "enabled" => false },
          "tools" => { "enabled" => false },
          "applications" => { "enabled" => false }
        },
        manifest.fetch("spec").fetch("layers")
      )
      github = manifest.dig("spec", "compute_groups", 0, "delivery", "source", "github")
      assert_equal "https://github.com/acme/platform.git", github.fetch("repository_url")
      assert_equal "main", github.fetch("revision")
      assert_equal "environments/production", github.fetch("environment_path")
    end
  end

  def test_provider_supported_includes_cached_release_blueprint_roots
    Dir.mktmpdir("opsd-template-store") do |workspace|
      cached_blueprint_root = File.join(workspace, ".opsd", "cache", "releases", "digitalocean", "main", "modules", "digitalocean", "blueprints")
      FileUtils.mkdir_p(cached_blueprint_root)
      File.write(File.join(cached_blueprint_root, "kubernetes-foundation.yaml"), <<~YAML)
        id: kubernetes-foundation
        title: Kubernetes foundation
        variants:
          - id: kubernetes
            title: Kubernetes Runtime
      YAML

      commit_cached_provider(File.dirname(cached_blueprint_root))
      store = OPSd::TemplateStore.new(app_root: File.expand_path("..", __dir__), workspace_root: workspace)

      assert store.provider_supported?("digitalocean")
      assert_equal ["kubernetes-foundation"], store.blueprint_ids(provider: "digitalocean")
    end
  end

  def test_cached_release_blueprint_entries_are_loaded_from_main_release_first
    Dir.mktmpdir("opsd-template-store") do |workspace|
      main_root = File.join(workspace, ".opsd", "cache", "releases", "digitalocean", "main", "modules", "digitalocean", "blueprints")
      alt_root = File.join(workspace, ".opsd", "cache", "releases", "digitalocean", "v1.0.0", "modules", "digitalocean", "blueprints")

      FileUtils.mkdir_p(main_root)
      FileUtils.mkdir_p(alt_root)
      File.write(File.join(main_root, "kubernetes-foundation.yaml"), <<~YAML)
        id: kubernetes-foundation
        title: Main Release Blueprint
        variants:
          - id: vm
            title: VM Runtime
      YAML
      File.write(File.join(alt_root, "kubernetes-foundation.yaml"), <<~YAML)
        id: kubernetes-foundation
        title: Older Blueprint
        variants:
          - id: vm
            title: VM Runtime
      YAML

      [main_root, alt_root].each { |root| commit_cached_provider(File.dirname(root)) }
      store = OPSd::TemplateStore.new(app_root: File.expand_path("..", __dir__), workspace_root: workspace)

      assert_equal "Main Release Blueprint", store.blueprint(provider: "digitalocean", id: "kubernetes-foundation")[:title]
    end
  end

  def test_providers_are_filtered_by_active_contract_providers
    Dir.mktmpdir("opsd-template-store") do |workspace|
      digitalocean_root = File.join(workspace, "modules", "digitalocean", "blueprints")
      aws_root = File.join(workspace, "modules", "aws", "blueprints")

      FileUtils.mkdir_p(digitalocean_root)
      FileUtils.mkdir_p(aws_root)

      contract_store = OPSd::ContractStore.new(app_root: File.expand_path("..", __dir__))
      store = OPSd::TemplateStore.new(
        app_root: File.expand_path("..", __dir__),
        workspace_root: workspace,
        contract_store: contract_store
      )

      assert_equal ["digitalocean"], store.providers
      assert store.provider_supported?("digitalocean")
      refute store.provider_supported?("aws")
    end
  end

  def test_local_provider_precedes_cached_blueprints_and_missing_provider_is_empty
    Dir.mktmpdir do |dir|
      store = OPSd::TemplateStore.new(app_root: File.expand_path("..", __dir__), workspace_root: dir)
      assert_nil store.product_blueprint_root
      assert_empty store.blueprint_entries
      assert_nil store.render_family_template("kubernetes")
      local = Pathname(dir).join("modules/digitalocean/blueprints")
      cached = Pathname(dir).join(".opsd/cache/releases/digitalocean/v1/modules/digitalocean/blueprints")
      [cached, local].each do |root|
        root.mkpath
        root.join("foundation.yaml").write("id: foundation\n")
        commit_cached_provider(root.parent) if root == cached
        assert_equal root.join("foundation.yaml"), store.blueprint(id: "foundation")[:path]
      end
    end
  end

  def test_template_and_blueprint_defaults_are_independent
    builder = OPSd::BlueprintManifest.new
    overrides = { "profile" => "large", "gitops_revision" => "release", "policies" => { "managed_output" => false } }
    preview = builder.family_template("kubernetes", overrides, provider: "digitalocean")
    fragment = preview["spec"].slice("compute_groups", "policies")
    variant = { "id" => "cluster", "family" => "kubernetes", "stack" => "kubernetes-foundation", "manifest" => fragment }
    resolution = { repo: "local-workspace", version: "local-workspace", commit: "a" * 40 }
    build = -> { builder.build({ id: "demo" }, variant, provider: "digitalocean", resolution:) }
    first = build.call
    %w[layers policies compute_groups nodes caches databases load_balancers object_storage cdn_endpoints].each do |key|
      assert_equal preview["spec"][key], first["spec"][key]
    end
    assert_equal false, first.dig("spec", "policies", "managed_output")
    assert_equal "large", first.dig("spec", "compute_groups", 0, "profile")
    first["spec"]["layers"].clear
    first.dig("spec", "compute_groups", 0, "delivery", "source", "github")["revision"] = "changed"
    second = build.call
    assert_equal "release", second.dig("spec", "compute_groups", 0, "delivery", "source", "github", "revision")
    assert second.dig("spec", "layers", "bootstrap", "enabled")
    assert_equal "release", overrides["gitops_revision"]
  end
end
