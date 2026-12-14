# frozen_string_literal: true

module OPSd
  class BlueprintManifest
    def build(blueprint, variant, provider:, resolution:)
      manifest = variant.fetch("manifest", nil)
      unless manifest.is_a?(Hash)
        raise "Blueprint #{blueprint[:id]} variant #{variant.fetch('id')} must define variant.manifest as a v2 bootstrap mapping"
      end

      metadata_name = "#{blueprint[:id]}-#{variant.fetch('id')}"
      spec_fragment = deep_clone(manifest)
      defaults = spec_fragment["defaults"].is_a?(Hash) ? spec_fragment["defaults"] : {}
      defaults["project"] ||= metadata_name
      defaults["network"] ||= "shared"
      defaults["dns_zone"] ||= manifest_dns_zone(spec_fragment)

      data = {
        "apiVersion" => "opsd.io/v2alpha1",
        "kind" => "Environment",
        "metadata" => {
          "name" => metadata_name,
          "environment" => "development",
          "region" => "fra1",
          "tags" => ["managed-by-opsd"],
          "labels" => {}
        },
        "spec" => {
          "provider" => provider,
          "origin" => {
            "blueprint" => blueprint[:id],
            "variant" => variant.fetch("id"),
            "family" => variant.fetch("family"),
            "stack" => variant.fetch("stack"),
            "modules" => {
              "repo" => resolution.fetch(:repo),
              "version" => resolution.fetch(:version),
              "commit" => resolution.fetch(:commit)
            }
          },
          "defaults" => defaults,
          "compute_groups" => Array(spec_fragment["compute_groups"]),
          "nodes" => Array(spec_fragment["nodes"]),
          "databases" => Array(spec_fragment["databases"]),
          "caches" => Array(spec_fragment["caches"]),
          "load_balancers" => Array(spec_fragment["load_balancers"]),
          "object_storage" => Array(spec_fragment["object_storage"]),
          "cdn_endpoints" => Array(spec_fragment["cdn_endpoints"]),
          "layers" => spec_fragment["layers"].is_a?(Hash) ? spec_fragment["layers"] : {},
          "policies" => default_v2_policies.merge(spec_fragment["policies"].is_a?(Hash) ? spec_fragment["policies"] : {})
        }
      }

      normalize_droplet_defaults!(data["spec"]) if variant["family"] == "droplet"
      data
    end

    private

    def normalize_droplet_defaults!(spec)
      %w[compute_groups nodes].each do |section|
        Array(spec[section]).each do |entry|
          next unless entry.is_a?(Hash)

          normalize_public_ingress_ports_for_entry!(entry)
          security = entry["security"]
          next if security.is_a?(Hash) && security.dig("egress", "preset")

          public = entry.fetch("exposure", {}).fetch("public", true)
          entry["security"] = {
            "egress" => {
              "preset" => public ? "web" : "open"
            }
          }
        end
      end
    end

    def normalize_public_ingress_ports_for_entry!(entry)
      exposure = entry["exposure"]
      return unless exposure.is_a?(Hash)
      return unless exposure.fetch("public", true)
      return if exposure["ports"].is_a?(Array) && !exposure["ports"].empty?

      exposure["ports"] = default_public_ingress_ports_for_entry(entry)
    end

    def default_public_ingress_ports_for_entry(entry)
      port = entry["port"]
      return [port] if port.is_a?(Integer) && port.positive?

      role = entry["role"].to_s
      return [22] if role == "bastion"

      [80, 443]
    end

    def default_v2_policies
      {
        "drift_detection" => "strict",
        "managed_output" => true
      }
    end

    def manifest_dns_zone(spec_fragment)
      exposure_sources = []
      exposure_sources.concat(Array(spec_fragment["compute_groups"]).filter_map { |entry| entry["exposure"] if entry.is_a?(Hash) })
      exposure_sources.concat(Array(spec_fragment["nodes"]).filter_map { |entry| entry["exposure"] if entry.is_a?(Hash) })
      exposure_sources.concat(Array(spec_fragment["load_balancers"]).filter_map { |entry| entry["dns"] if entry.is_a?(Hash) })
      exposure_sources.concat(Array(spec_fragment["cdn_endpoints"]).filter_map { |entry| entry["dns"] if entry.is_a?(Hash) })

      exposure_sources.each do |exposure|
        next unless exposure.is_a?(Hash)
        return exposure["domain"] unless exposure["domain"].nil? || exposure["domain"].to_s.empty?
      end

      nil
    end

    def deep_clone(value)
      Marshal.load(Marshal.dump(value))
    end
  end
end
