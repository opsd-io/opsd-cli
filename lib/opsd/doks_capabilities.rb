# frozen_string_literal: true

module OPSd
  # Older module releases advertised generic manifest edits that the DOKS
  # composer never translated into resources. Check this even for pinned releases.
  module DoksCapabilities
    UNSUPPORTED = {
      "nodes" => "Configure spec.layers.infrastructure.components.bastion with SSH keys and ssh_allow_cidrs.",
      "load_balancers" => "For Kubernetes ingress, configure the gateway-api component.",
      "object_storage" => "Manage Spaces separately from the DOKS foundation.",
      "cdn_endpoints" => "Manage CDN endpoints and their origins separately from the DOKS foundation."
    }.freeze

    module_function

    def validate!(manifest)
      return unless manifest.doks?

      errors = UNSUPPORTED.filter_map do |section, hint|
        entries = manifest.spec[section]
        next unless entries.is_a?(Array) && entries.any?

        "spec.#{section} is not rendered by DOKS (kubernetes-foundation/kubernetes). Remove these entries. #{hint}"
      end

      groups = manifest.compute_groups
      unless groups.size == 1 && groups.first.is_a?(Hash) && groups.first["type"] == "cluster"
        errors << "spec.compute_groups must contain exactly one cluster for the DOKS foundation"
      end
      manifest.databases.each_with_index do |entry, index|
        next unless entry.is_a?(Hash) && !%w[postgres mysql].include?(entry["engine"])

        errors << "spec.databases[#{index}].engine must be postgres or mysql for the DOKS foundation"
      end
      if manifest.caches.size > 1 || manifest.caches.any? { |entry| entry.is_a?(Hash) && entry["engine"] != "valkey" }
        errors << "spec.caches supports at most one valkey cache for the DOKS foundation"
      end
      raise Manifest::ValidationError.new(errors) unless errors.empty?
    end
  end
end
