# frozen_string_literal: true

require "pathname"
require "yaml"
require_relative "module_catalog"

module OPSd
  class ProviderCatalogStore
    class MissingMetadataError < RuntimeError; end

    def initialize(workspace_root:, allow_cached: true)
      @workspace_root = Pathname(workspace_root)
      @allow_cached = allow_cached
    end

    def profile_catalog(provider)
      catalog(provider, "profiles")
    end

    def addons_catalog(provider)
      catalog(provider, "addons")
    end

    private

    def catalog(provider, section)
      path = @workspace_root.join("modules", provider.to_s, "opsd.yaml")
      read_catalog(path, provider, section)
    rescue MissingMetadataError
      # Manifest operations already selected a revision and must stay in that tree.
      raise unless @allow_cached

      cached = cached_metadata_path_for(provider)
      raise unless cached

      read_catalog(cached, provider, section)
    end

    def read_catalog(path, provider, section)
      raise "Expected a regular file for provider metadata: #{path}" unless path.stat.file?

      data = YAML.load_file(path)
      raise "Provider metadata for #{provider} is not a valid mapping: #{path}" unless data.is_a?(Hash)
      return data[section] if data[section].is_a?(Hash)

      raise "Provider metadata for #{provider} does not define a valid #{section} catalog in #{path}"
    rescue Errno::ENOENT
      raise MissingMetadataError, "Provider metadata not found for #{provider}: #{path}. Restore opsd.yaml for this revision."
    rescue Psych::SyntaxError
      raise "Provider metadata for #{provider} contains invalid YAML: #{path}"
    end

    def cached_metadata_path_for(provider)
      root = ModuleCatalog.new(workspace_root: @workspace_root).cached_provider_root(provider.to_s)
      root&.join("opsd.yaml")
    end
  end
end
