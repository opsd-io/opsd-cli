# frozen_string_literal: true

require "pathname"
require "yaml"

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
      root = @workspace_root.join(".opsd", "cache", "releases", provider.to_s)
      preferred = root.join("main", "modules", provider.to_s, "opsd.yaml")
      return preferred if present?(preferred)

      root.children.sort_by(&:basename).reverse_each do |release|
        next if release.basename.to_s == "main" || !release.directory?

        path = release.join("modules", provider.to_s, "opsd.yaml")
        return path if present?(path)
      end
      nil
    rescue Errno::ENOENT
      nil
    end

    # Pathname#file? also returns false for access errors and non-regular files.
    def present?(path)
      path.stat
      true
    rescue Errno::ENOENT
      false
    end
  end
end
