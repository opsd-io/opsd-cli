# frozen_string_literal: true

require "json"
require "open3"
require "pathname"

module OPSd
  # The module source changes, but module labels and resource addresses stay stable.
  class DestroyProtection
    VARIANT = "protected-v1"
    RESOURCES = {
      "kubernetes" => %w[digitalocean_kubernetes_cluster this],
      "managed-database" => %w[digitalocean_database_cluster this],
      "managed-postgres" => %w[digitalocean_database_db app],
      "managed-mysql" => %w[digitalocean_database_db app]
    }.freeze

    def initialize(manifest)
      @manifest = manifest
    end

    def self.requested?(entry)
      entry.is_a?(Hash) && entry["lifecycle"].is_a?(Hash) && entry["lifecycle"]["prevent_destroy"] == true
    end

    def self.module_path(name, entry)
      requested?(entry) ? "#{VARIANT}/#{name}" : name
    end

    def requests
      @requests ||= Manifest::RESOURCE_SECTIONS.each_with_object({}) do |section, result|
        entries = @manifest.spec[section]
        next unless entries.is_a?(Array)

        entries.each_with_index do |entry, index|
          next unless self.class.requested?(entry)

          result["spec.#{section}[#{index}].lifecycle.prevent_destroy"] = modules_for(section, index, entry)
        end
      end
    end

    def unsupported_fields
      requests.filter_map do |path, names|
        "#{path} is supported only for the primary DigitalOcean Kubernetes cluster and its PostgreSQL or MySQL databases" unless names
      end
    end

    def verify!(workspace_root, source: nil, pin: nil)
      return if requests.empty?

      errors = unsupported_fields
      raise Manifest::ValidationError.new(errors) unless errors.empty?

      root = Pathname(workspace_root).join("modules", "digitalocean")
      commit = source && (source[:commit] || source["commit"])
      if source && !Manifest::GIT_COMMIT_PATTERN.match?(commit.to_s)
        reject!("requires a pinned provider module commit")
      end
      reject!("does not match the locked provider module revision") if pin && pin["commit"] != commit

      # ModuleCatalog already verified the full tree digest for synchronized sources.
      # For remote sources inspect the Git object, ignoring uncommitted changes.
      revision = commit unless source && (source[:synced] || source["synced"] || pin&.fetch("tree_sha256", nil))
      supported = requests.values.flatten.uniq.select { |name| protected_module?(root, name, revision) }
      requests.each do |path, names|
        (names - supported).each do |name|
          errors << "#{path} requires modules/#{VARIANT}/#{name} in the selected provider modules. Select a compatible revision and update the lock."
        end
      end
      raise Manifest::ValidationError.new(errors) unless errors.empty?
    end

    private

    def protected_module?(root, name, revision)
      folder = "modules/#{VARIANT}/#{name}"
      override = "#{folder}/override.tf.json"
      if revision
        return false unless system("git", "-C", root.to_s, "cat-file", "-e", "#{revision}:#{folder}/main.tf", err: File::NULL)

        content, status = Open3.capture2("git", "-C", root.to_s, "show", "#{revision}:#{override}", err: File::NULL)
        return false unless status.success?
      else
        return false unless root.join(folder, "main.tf").file?

        content = root.join(override).read
      end

      keys = ["resource", *RESOURCES.fetch(name), "lifecycle", "prevent_destroy"]
      keys.reduce(JSON.parse(content)) { |value, key| value[key] if value.is_a?(Hash) } == true
    rescue Errno::ENOENT, JSON::ParserError
      false
    end

    def modules_for(section, index, entry)
      return unless @manifest.provider == "digitalocean" && @manifest.family == "kubernetes"

      case section
      when "compute_groups"
        ["kubernetes"] if index.zero? && entry["type"] == "cluster"
      when "databases"
        ["managed-#{entry['engine']}", "managed-database"] if %w[postgres mysql].include?(entry["engine"])
      end
    end

    def reject!(message)
      raise Manifest::ValidationError.new(requests.keys.map { |path| "#{path} #{message}" })
    end
  end
end
