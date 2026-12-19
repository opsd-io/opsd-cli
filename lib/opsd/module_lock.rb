# frozen_string_literal: true

require "pathname"
require_relative "manifest_yaml"

module OPSd
  module ModuleLock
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

    def synchronized?(path)
      raise "Expected a regular module lock: #{path}" if path.symlink?
      return false unless path.file?

      lock = ManifestYaml.load_file(path)
      pin = lock["provider_modules"] if lock.is_a?(Hash)
      pin.is_a?(Hash) && pin.key?("tree_sha256")
    end
  end
end
