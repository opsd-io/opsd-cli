# frozen_string_literal: true

require "pathname"
require "yaml"

require_relative "blueprint_manifest"
require_relative "doks_capabilities"

module OPSd
  class TemplateStore
    FAMILIES = %w[kubernetes].freeze
    DEFAULT_PROVIDER = "digitalocean"

    FAMILY_DESCRIPTIONS = {
      "kubernetes" => "Managed Kubernetes cluster baseline"
    }.freeze

    FAMILY_TEMPLATE_PATHS = {
      "kubernetes" => "examples/kubernetes-environment.yaml"
    }.freeze

    def initialize(app_root:, workspace_root:, contract_store: nil, allow_cached: true)
      @app_root = Pathname(app_root)
      @workspace_root = Pathname(workspace_root)
      @contract_store = contract_store
      @allow_cached = allow_cached
    end

    def providers
      discovered = provider_roots.keys | cached_provider_roots.keys
      active = contract_active_provider_names
      active.empty? ? discovered.sort : (discovered & active).sort
    end

    def families(provider: DEFAULT_PROVIDER)
      return [] unless provider_supported?(provider)

      FAMILIES
    end

    def family_descriptions(provider: DEFAULT_PROVIDER)
      return {} unless provider_supported?(provider)

      FAMILY_DESCRIPTIONS
    end

    def provider_supported?(provider)
      discovered = provider_roots.key?(provider) || cached_provider_roots.key?(provider)
      return false unless discovered

      active = contract_active_provider_names
      return true if active.empty?

      active.include?(provider.to_s)
    end

    def family_template(family, provider: DEFAULT_PROVIDER)
      return nil unless provider_supported?(provider)

      template_path = FAMILY_TEMPLATE_PATHS[family]
      return nil unless template_path

      @app_root.join(template_path).read
    end

    def blueprint_entries(provider: DEFAULT_PROVIDER)
      root = product_blueprint_root(provider: provider)
      return [] unless root&.directory?

      root.children
          .select(&:file?)
          .select { |path| path.extname == ".yaml" }
          .sort_by(&:basename)
          .filter_map { |path| load_product_blueprint(path, provider) }
    end

    def blueprint_ids(provider: DEFAULT_PROVIDER)
      blueprint_entries(provider: provider).map { |entry| entry[:id] }
    end

    def blueprint(provider: DEFAULT_PROVIDER, id:)
      blueprint_entries(provider: provider).find { |entry| entry[:id] == id }
    end

    def product_blueprint_root(provider: DEFAULT_PROVIDER)
      return nil unless provider_supported?(provider)

      path = @workspace_root.join("modules", provider.to_s, "blueprints")
      return path if path.directory?

      cached_blueprint_root(provider) if @allow_cached
    end

    def render_family_template(family, overrides = {}, provider: DEFAULT_PROVIDER)
      return nil if family_template(family, provider: provider).nil?

      YAML.dump(BlueprintManifest.new.family_template(family, overrides, provider:))
    end

    private

    def load_product_blueprint(path, provider)
      data = YAML.load_file(path)
      return nil unless data.is_a?(Hash)

      if provider == "digitalocean"
        Array(data["variants"]).each do |variant|
          next unless variant.is_a?(Hash) && variant["family"] == "kubernetes"

          next unless variant["capabilities"].is_a?(Hash)

          editable = variant.dig("capabilities", "editable")
          editable.delete_if { |key, _| DoksCapabilities::UNSUPPORTED.key?(key) } if editable.is_a?(Hash)
        end
      end

      {
        id: data["id"] || path.basename(".yaml").to_s,
        title: data["title"] || humanize_blueprint_id(path.basename(".yaml").to_s),
        description: data["description"] || "",
        usecases: Array(data["usecases"]),
        audiences: Array(data["audiences"]),
        provider: data["provider"] || provider,
        variants: Array(data["variants"]),
        path: path
      }
    rescue Psych::SyntaxError
      nil
    end

    def provider_roots
      # Long-lived MCP sessions can synchronize modules between catalog reads.
      discover_provider_roots
    end

    def cached_provider_roots
      @allow_cached ? discover_cached_provider_roots : {}
    end

    def discover_provider_roots
      modules_root = @workspace_root.join("modules")
      return {} unless modules_root.directory?

      modules_root.children.select(&:directory?).each_with_object({}) do |provider_path, memo|
        provider = provider_path.basename.to_s
        blueprint_root = provider_path.join("blueprints")
        memo[provider] = blueprint_root if blueprint_root.directory?
      end
    end

    def discover_cached_provider_roots
      releases_root = @workspace_root.join(".opsd", "cache", "releases")
      return {} unless releases_root.directory?

      releases_root.children.select(&:directory?).each_with_object({}) do |provider_path, memo|
        provider = provider_path.basename.to_s
        cached = cached_blueprint_root(provider)
        memo[provider] = cached if cached
      end
    end

    def cached_blueprint_root(provider)
      releases_root = @workspace_root.join(".opsd", "cache", "releases", provider)
      return nil unless releases_root.directory?

      preferred = releases_root.join("main", "modules", provider, "blueprints")
      return preferred if preferred.directory?

      candidates = releases_root.children.select(&:directory?).sort_by(&:basename).reverse
      candidates.each do |version_root|
        blueprint_root = version_root.join("modules", provider, "blueprints")
        return blueprint_root if blueprint_root.directory?
      end

      nil
    end

    def humanize_blueprint_id(id)
      id.split("-").map(&:capitalize).join(" ")
    end

    def contract_active_provider_names
      return [] unless @contract_store

      @contract_store.active_provider_names
    end
  end
end
