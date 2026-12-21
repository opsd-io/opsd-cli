# frozen_string_literal: true

require_relative "digitalocean_regions"

module OPSd
  class BlueprintManifest
    def build(blueprint, variant, provider:, resolution:, region: nil)
      manifest = variant.fetch("manifest", nil)
      unless manifest.is_a?(Hash)
        raise "Blueprint #{blueprint[:id]} variant #{variant.fetch('id')} must define variant.manifest as a v2 bootstrap mapping"
      end

      origin = {
        "blueprint" => blueprint[:id], "variant" => variant.fetch("id"),
        "family" => variant.fetch("family"), "stack" => variant.fetch("stack"),
        "modules" => { "repo" => resolution.fetch(:repo), "version" => resolution.fetch(:version),
                       "commit" => resolution.fetch(:commit) }
      }
      metadata = default_metadata("#{blueprint[:id]}-#{variant.fetch('id')}")
      metadata["region"] = region.strip unless region.to_s.strip.empty?
      assemble(provider, metadata, origin, manifest)
    end

    # A generic family preview has no selected provider revision. Never inject
    # the example GitOps repository into an actual provider blueprint.
    def family_template(family, overrides, provider:)
      raise "Unsupported template family: #{family}" unless family == "kubernetes"

      values = { "profile" => "s-2vcpu-4gb", "role" => "cluster" }.merge(overrides.transform_keys(&:to_s))
      metadata = default_metadata(values["name"])
      %w[environment region].each { |key| metadata[key] = values[key] if values[key] }
      environment = metadata.fetch("environment")
      metadata["name"] ||= "example-#{family}-#{environment}"
      metadata["tags"] = [environment, "managed-by-opsd", family]
      metadata["labels"] = { "environment" => environment, "managed_by" => "opsd",
                             "runtime" => family, "role" => values.fetch("role") }
      origin = {
        "blueprint" => nil, "variant" => nil, "family" => family, "stack" => nil,
        "modules" => { "repo" => nil, "version" => nil, "commit" => nil }
      }
      fragment = values.slice("policies", "layers", "defaults")
      fragment["compute_groups"] = [build_kubernetes_compute_group(values)]
      fragment["defaults"] = { "dns_zone" => values["dns_domain"] }.compact.merge(fragment.fetch("defaults", {}))
      assemble(values["provider"] || provider.to_s, metadata, origin, fragment)
    end

    private

    def default_metadata(name)
      { "name" => name, "environment" => "development", "region" => DigitalOceanRegions::DEFAULT,
        "tags" => ["managed-by-opsd"], "labels" => {} }
    end

    def assemble(provider, metadata, origin, fragment)
      spec = {
        "provider" => provider, "origin" => origin,
        "defaults" => { "project" => metadata.fetch("name"), "network" => "shared" }
      }
      defaults = fragment["defaults"]
      spec["defaults"].merge!(defaults) if defaults.is_a?(Hash)
      spec["defaults"]["dns_zone"] ||= manifest_dns_zone(fragment) if origin["blueprint"]
      %w[compute_groups nodes databases caches load_balancers object_storage cdn_endpoints].each do |section|
        spec[section] = Array(fragment[section])
      end
      spec["layers"] = fragment["layers"].is_a?(Hash) ? fragment["layers"] : default_layers_for(origin["family"])
      policies = fragment["policies"]
      spec["policies"] = default_v2_policies.merge(policies.is_a?(Hash) ? policies : {})
      data = deep_clone("apiVersion" => "opsd.io/v2alpha1", "kind" => "Environment", "metadata" => metadata, "spec" => spec)
      normalize_droplet_defaults!(data["spec"]) if origin["family"] == "droplet"
      data
    end

    def default_layers_for(family)
      return {} unless family == "kubernetes"

      {
        "bootstrap" => { "enabled" => true },
        "infrastructure" => { "enabled" => true },
        "monitoring" => { "enabled" => false },
        "tools" => { "enabled" => false },
        "applications" => { "enabled" => false }
      }
    end

    def build_kubernetes_compute_group(values)
      {
        "id" => "primary",
        "type" => "cluster",
        "role" => values.fetch("role"),
        "replicas" => 1,
        "profile" => values.fetch("profile"),
        "delivery" => {
          "mode" => values.fetch("delivery_mode", "gitops"),
          "source" => kubernetes_gitops_source(values),
          "bootstrap" => {},
          "env" => {},
          "secret_env" => {}
        }
      }
    end

    def kubernetes_gitops_source(values)
      {
        "mode" => "github",
        "github" => {
          "repository_url" => values.fetch("gitops_repository_url", "https://github.com/acme/platform.git"),
          "revision" => values.fetch("gitops_revision", "main"),
          "environment_path" => values.fetch("gitops_environment_path", "environments/production")
        }
      }
    end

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
