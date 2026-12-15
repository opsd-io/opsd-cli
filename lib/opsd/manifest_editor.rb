# frozen_string_literal: true

require_relative "destroy_protection"

module OPSd
  # Changes only the in-memory manifest. The caller validates and persists the result.
  class ManifestEditor
    SECTIONS = {
      "compute-group" => "compute_groups",
      "database" => "databases",
      "cache" => "caches",
      "object-storage" => "object_storage",
      "cdn-endpoint" => "cdn_endpoints",
      "load-balancer" => "load_balancers",
      "node" => "nodes"
    }.freeze

    def initialize(manifest)
      @doks = manifest.doks?
      @spec = manifest.spec
      @path = manifest.source_path
    end

    def add(target, entry)
      id = entry.fetch("id")
      raise "#{label(target)} #{id} already exists in #{@path}" if find(target, id)

      if target == "cdn-endpoint" && !find("object-storage", entry.fetch("origin"))
        raise "Object storage #{entry['origin']} does not exist in #{@path}"
      end

      @spec.fetch(SECTIONS.fetch(target)) << entry
    end

    def resize(target, id, profile)
      entry = fetch(target, id)
      if @doks && target == "compute-group" && entry.fetch("config", {}).key?("node_size")
        entry["config"]["node_size"] = profile
      end
      entry["profile"] = profile
    end

    def scale(id, replicas)
      group = fetch("compute-group", id)
      if @doks
        config = group["config"] ||= {}
        if config["node_auto_scale"]
          raise "Cannot scale an autoscaled DOKS pool. Set config.node_min_nodes and config.node_max_nodes instead."
        end

        config["node_count"] = replicas
      end
      group["replicas"] = replicas
    end

    def attach(id, balancer_id)
      group = fetch("compute-group", id)
      fetch("load-balancer", balancer_id)
      attachments = Array(group["attach_to"])
      attachments << balancer_id unless attachments.include?(balancer_id)
      group["attach_to"] = attachments
    end

    def detach(id, balancer_id)
      group = fetch("compute-group", id)
      unless Array(group["attach_to"]).include?(balancer_id)
        raise "Compute group #{id} is not attached to load balancer #{balancer_id}"
      end

      remove_reference(group, "attach_to", balancer_id)
    end

    def remove(target, id)
      resources = entries(target)
      index = resources.index { |entry| entry.is_a?(Hash) && entry["id"] == id }
      raise "#{label(target)} #{id} not found in #{@path}" unless index

      if DestroyProtection.requested?(resources[index])
        raise "Cannot remove #{label(target)} #{id} while lifecycle.prevent_destroy is true"
      end

      resources.delete_at(index)

      case target
      when "database", "cache", "object-storage"
        %w[compute-group node].each do |owner|
          entries(owner).each { |item| remove_reference(item, "links", id) }
        end
        if target == "object-storage"
          @spec["cdn_endpoints"] = entries("cdn-endpoint").reject { |item| item.is_a?(Hash) && item["origin"] == id }
        end
      when "load-balancer"
        entries("compute-group").each { |group| remove_reference(group, "attach_to", id) }
      end
    end

    private

    def label(target)
      target == "cdn-endpoint" ? "CDN endpoint" : target.tr("-", " ").capitalize
    end

    def entries(target)
      Array(@spec[SECTIONS.fetch(target)])
    end

    def find(target, id)
      entries(target).find { |entry| entry.is_a?(Hash) && entry["id"] == id }
    end

    def fetch(target, id)
      find(target, id) || raise("#{label(target)} #{id} not found in #{@path}")
    end

    def remove_reference(entry, key, id)
      return unless entry.is_a?(Hash)

      remaining = Array(entry[key]).reject { |value| value == id }
      if remaining.empty?
        entry.delete(key)
      else
        entry[key] = remaining
      end
    end
  end
end
