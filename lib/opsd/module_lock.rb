# frozen_string_literal: true

require "pathname"
require_relative "manifest"
require_relative "manifest_yaml"

module OPSd
  module ModuleLock
    REVISION_FIELDS = %w[repo version commit].freeze
    module_function

    # A nested environment may share the synchronized workspace trees. Never
    # search ancestor repositories or inherit an unrelated release-only lock.
    def path_for(manifest, workspace_root:)
      # Init selects a variant-dependent default filename in the current directory.
      directory = manifest ? Pathname(manifest).expand_path.dirname : Pathname.pwd
      adjacent = directory.join("opsd.lock.yaml")
      return adjacent if adjacent.exist? || adjacent.symlink? || !workspace_root

      root = Pathname(workspace_root).expand_path
      shared = root.join("opsd.lock.yaml")
      return adjacent if adjacent == shared || !shared.file?

      # Init can target directories which have not been created yet.
      parent = directory.ascend.find(&:exist?)
      return adjacent unless parent && parent.realpath.ascend.include?(root.realpath)

      synchronized?(shared) ? shared : adjacent
    end

    def read(path)
      raise "Expected a regular module lock: #{path}" if path.symlink?
      return unless path.file?

      lock = ManifestYaml.load_file(path)
      raise "Invalid opsd.lock.yaml: expected a mapping" unless lock.is_a?(Hash)

      lock
    end

    def provider_pin!(lock, provider:, origin: nil, allow_preview: false)
      pin = lock["provider_modules"] if lock.is_a?(Hash)
      raise "Missing provider_modules in opsd.lock.yaml" unless pin.is_a?(Hash)
      unless provider.is_a?(String) && !provider.empty? && pin["provider"] == provider
        raise "Provider mismatch between opsd.lock.yaml and spec.provider"
      end
      REVISION_FIELDS.each do |key|
        value = pin[key]
        raise "Invalid provider_modules.#{key} in opsd.lock.yaml" unless value.is_a?(String) && !value.strip.empty?
      end

      # Unversioned local previews cannot be synchronized or exported.
      preview = pin.values_at(*REVISION_FIELDS) == %w[local-workspace local-workspace unknown]
      return pin if allow_preview && preview && !pin.key?("tree_sha256") && !lock.key?("kubernetes_modules")

      unless Manifest::GIT_COMMIT_PATTERN.match?(pin["commit"])
        raise "Expected a full commit in opsd.lock.yaml provider_modules.commit"
      end
      if Manifest::GIT_COMMIT_PATTERN.match?(pin["version"]) && pin["version"] != pin["commit"]
        raise "Inconsistent provider release and commit in opsd.lock.yaml"
      end
      if origin
        REVISION_FIELDS.each do |key|
          unless origin.is_a?(Hash) && origin[key] == pin[key]
            raise "Module mismatch: opsd.lock.yaml provider_modules.#{key} disagrees with spec.origin.modules.#{key}"
          end
        end
      end
      pin
    end

    def synchronized?(path)
      lock = read(path)
      return false unless lock

      # A damaged shared lock must not silently become an unpinned nested preview.
      pin = lock["provider_modules"]
      lock.key?("kubernetes_modules") || (pin.is_a?(Hash) && pin.key?("tree_sha256"))
    end
  end
end
