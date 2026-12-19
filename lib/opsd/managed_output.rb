# frozen_string_literal: true

require "digest"
require "json"
require "pathname"
require "yaml"

require_relative "manifest_yaml"
require_relative "module_lock"

module OPSd
  class ManagedOutput
    INDEX = ".opsd-managed.json"
    HASH = /\A[0-9a-f]{64}\z/

    def initialize(root)
      @root = Pathname(root).expand_path
      raise "Expected a rendered directory" if @root.symlink? || !@root.directory?
    end

    def record(manifest, lock)
      return unless manifest.dig("spec", "policies", "managed_output") == true

      index = {
        "version" => 1,
        "strict" => manifest.dig("spec", "policies", "drift_detection") == "strict",
        "manifest" => fingerprint(manifest.data),
        "lock" => lock && fingerprint(lock),
        "files" => inventory
      }
      @root.join(INDEX).open("wx", 0o600) { |io| io.puts JSON.pretty_generate(index) }
    end

    def compare(source: nil, workspace_root: nil)
      index = read_index
      expected = index.fetch("files")
      actual = inventory(expected:)
      changes = expected.filter_map do |path, hash|
        next if actual[path] == hash

        [actual.key?(path) ? "modified" : "missing", path]
      end
      changes.concat(extra_paths(actual, expected))
      if source
        source = Pathname(source).expand_path
        changes << ["input", "manifest"] if input_hash(source, manifest: true) != index["manifest"]
        lock = ModuleLock.path_for(source, workspace_root:)
        changes << ["input", "lock"] if input_hash(lock) != index["lock"]
      end
      changed = changes.any? { |kind, _| index["strict"] || %w[modified missing input].include?(kind) }
      [changes, changed]
    end

    private

    # Group OpenTofu and Terraform downloads at the render root only. Keep
    # symlinks and other special files visible, even inside the working tree.
    def extra_paths(actual, expected)
      extras = []
      working = false
      (actual.keys - expected.keys).each do |path|
        if actual[path] == :extra && path.start_with?(".terraform/")
          working = true
        elsif actual[path] == :extra && path == ".terraform.lock.hcl"
          extras << ["provider-lock", path]
        else
          extras << ["unmanaged", path]
        end
      end
      extras << ["working", ".terraform/"] if working
      extras
    end

    def fingerprint(value)
      Digest::SHA256.hexdigest(JSON.generate(canonical(value)))
    end

    def canonical(value)
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.to_h.transform_values { |v| canonical(v) }
      when Array then value.map { |v| canonical(v) }
      else value
      end
    end

    def input_hash(path, manifest: false)
      return nil unless path.exist? || path.symlink?
      raise "Input must be a regular file" if path.symlink? || !path.file?

      fingerprint(manifest ? ManifestYaml.load_file(path) : YAML.safe_load_file(path))
    rescue Psych::Exception
      raise "Cannot parse the supplied manifest or module lock"
    end

    def read_index
      path = @root.join(INDEX)
      raise "No managed baseline. Render again with managed_output enabled." if path.symlink? || !path.file?

      index = JSON.parse(path.read)
      valid = index.is_a?(Hash) && index["version"] == 1 && [true, false].include?(index["strict"]) &&
              HASH === index["manifest"] && index.key?("lock") && (index["lock"].nil? || HASH === index["lock"]) &&
              index["files"].is_a?(Hash) && index["files"].key?("opsd.manifest.yaml") &&
              index["files"].all? do |name, digest|
                !name.empty? && name != INDEX && !name.include?("\0") && !name.start_with?("/") &&
                  name.split("/", -1).none? { |part| ["", ".", ".."].include?(part) } && HASH === digest
              end
      raise "Invalid managed baseline" unless valid

      index
    rescue JSON::ParserError
      raise "Invalid managed baseline"
    end

    # Walk the actual tree. Never open a path supplied by the baseline or
    # follow a symlink in the output, including a replacement directory.
    def inventory(dir = @root, files = {}, expected: nil)
      dir.children.sort.each do |path|
        name = path.relative_path_from(@root).to_s
        next if name == INDEX

        stat = path.lstat
        if stat.directory?
          inventory(path, files, expected:)
        elsif stat.file? && expected && !expected.key?(name)
          # Extra files have no recorded digest. Avoid opening state files,
          # provider binaries or any other user-supplied contents.
          files[name] = :extra
        elsif stat.file?
          digest = Digest::SHA256.new
          File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
            while (chunk = file.read(65_536))
              digest.update(chunk)
            end
          end
          files[name] = digest.hexdigest
        else
          files[name] = :special
        end
      end
      files
    end
  end
end
