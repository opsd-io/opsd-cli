# frozen_string_literal: true

require "uri"

require_relative "destroy_protection"
require_relative "digitalocean_regions"

require_relative "manifest/layer_validation"
require_relative "manifest/network_validation"
require_relative "manifest/structure"

module OPSd
  class Manifest
    include LayerValidation
    include NetworkValidation

    COMPUTE_FAMILIES = { "vm" => "droplet", "cluster" => "kubernetes" }.freeze
    RESOURCE_SECTIONS = %w[compute_groups nodes databases caches load_balancers object_storage cdn_endpoints].freeze
    SUPPORTED_PROVIDERS = %w[digitalocean aws azure gcp].freeze
    SUPPORTED_EGRESS_PRESETS = %w[open web dns_only].freeze
    KUBERNETES_COMPONENT_KEYS = %w[enabled values provider_overrides].freeze
    KUBERNETES_COMPONENT_ID_PATTERN = /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
    DOKS_NAME_PATTERN = /\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/
    GIT_COMMIT_PATTERN = /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/i
    VPC_UUID_PATTERN = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i
    KUBERNETES_LAYERS = [
      {
        "id" => "bootstrap",
        "order" => 0,
        "directory" => "00-bootstrap",
        "name" => "Bootstrap",
        "description" => "Bootstrap GitOps by applying the root app-of-apps.",
        "default_enabled" => true
      }.freeze,
      {
        "id" => "infrastructure",
        "order" => 10,
        "directory" => "10-infrastructure",
        "name" => "Infrastructure",
        "description" => "Provider and cluster infrastructure integrations.",
        "default_enabled" => true
      }.freeze,
      {
        "id" => "monitoring",
        "order" => 20,
        "directory" => "20-monitoring",
        "name" => "Monitoring",
        "description" => "Metrics, logs, alerts and dashboards.",
        "default_enabled" => false
      }.freeze,
      {
        "id" => "tools",
        "order" => 30,
        "directory" => "30-tools",
        "name" => "Tools",
        "description" => "Ingress, certificates, DNS and registries.",
        "default_enabled" => false
      }.freeze,
      {
        "id" => "applications",
        "order" => 40,
        "directory" => "40-applications",
        "name" => "Applications",
        "description" => "Application namespaces and workloads.",
        "default_enabled" => false
      }.freeze
    ].freeze

    class ValidationError < StandardError
      attr_reader :errors

      def initialize(errors)
        super("Manifest is invalid")
        @errors = errors
      end
    end

    attr_reader :data, :source_path

    def initialize(data, source_path: nil, profile_catalog: nil, supported_providers: SUPPORTED_PROVIDERS)
      @data = data
      @source_path = source_path
      @profile_catalog = profile_catalog.is_a?(Hash) ? profile_catalog : {}
      @supported_providers = Array(supported_providers).map(&:to_s)
    end

    def validate!
      errors = Structure.new.errors(data)
      raise ValidationError.new(errors) unless data.is_a?(Hash)

      if data["spec"].is_a?(Hash)
        errors.concat(validate_v2_manifest)
        errors.concat(region_errors)
        errors.concat(validate_doks_config) if doks?
        errors.concat(validate_provider_v2_scope)
        errors.concat(DestroyProtection.new(self).unsupported_fields)
      end

      raise ValidationError.new(errors.uniq) unless errors.empty?
    end

    def api_version
      data["apiVersion"]
    end

    def family
      origin["family"]
    end

    def provider
      dig("spec", "provider")
    end

    def metadata_name
      dig("metadata", "name")
    end

    def environment
      dig("metadata", "environment")
    end

    def region
      dig("metadata", "region")
    end

    def workload_kind
      workload_kind_for(primary_compute_entry)
    end

    def workload_topology
      workload_topology_for(primary_compute_entry)
    end

    def workload_profile
      if family == "spaces"
        primary_object_storage&.fetch("profile", nil)
      else
        primary_compute_entry&.fetch("profile", nil)
      end
    end

    def workload_image
      primary_compute_entry&.fetch("image", nil)
    end

    def workload_port
      primary_compute_entry&.fetch("port", nil)
    end

    def workload_instances
      primary_compute_group&.fetch("replicas", nil)
    end

    def composer_stack
      origin["stack"]
    end

    def composer_blueprint
      origin["blueprint"]
    end

    def composer_variant
      origin["variant"]
    end

    def spec
      data.fetch("spec", {})
    end

    def security
      value = spec["security"]
      value.is_a?(Hash) ? value : {}
    end

    def security_egress
      value = security["egress"]
      value.is_a?(Hash) ? value : {}
    end

    def security_egress_for(resource)
      value = resource.is_a?(Hash) ? resource["security"] : nil
      egress = value.is_a?(Hash) ? value["egress"] : nil
      return egress if egress.is_a?(Hash)

      security_egress
    end

    def origin
      value = spec["origin"]
      value.is_a?(Hash) ? value : {}
    end

    def dig(*keys)
      keys.reduce(data) do |memo, key|
        memo.is_a?(Hash) ? memo[key] : nil
      end
    end

    def compute_groups
      value = spec["compute_groups"]
      value.is_a?(Array) ? value : []
    end

    def nodes
      value = spec["nodes"]
      value.is_a?(Array) ? value : []
    end

    def databases
      value = spec["databases"]
      value.is_a?(Array) ? value : []
    end

    def caches
      value = spec["caches"]
      value.is_a?(Array) ? value : []
    end

    def load_balancers
      value = spec["load_balancers"]
      value.is_a?(Array) ? value : []
    end

    def object_storage
      value = spec["object_storage"]
      value.is_a?(Array) ? value : []
    end

    def cdn_endpoints
      value = spec["cdn_endpoints"]
      value.is_a?(Array) ? value : []
    end

    def primary_compute_group
      compute_groups.first
    end

    def primary_kubernetes_config
      group = primary_compute_group
      group.is_a?(Hash) && group["config"].is_a?(Hash) ? group["config"] : {}
    end

    def doks?
      provider == "digitalocean" && family == "kubernetes"
    end

    # Blueprint creation can write a draft before full manifest validation.
    def validate_blueprint_metadata!
      errors = region_errors
      errors.concat(doks_name_errors) if doks?
      raise ValidationError.new(errors) unless errors.empty?
    end

    # v0.3.0 used one worker when node_count was omitted, even if a past
    # scale command wrote a different replicas value. Preserve deployed sizes.
    def doks_node_count
      primary_kubernetes_config.fetch("node_count", 1)
    end

    def self.doks_node_bounds(config)
      [config.fetch("node_min_nodes", 1), config.fetch("node_max_nodes", 3)]
    end

    def doks_count_warning
      return unless doks?
      return if primary_kubernetes_config["node_auto_scale"] || !primary_compute_group.is_a?(Hash)
      return if workload_instances == doks_node_count

      "DOKS uses config.node_count (#{doks_node_count}, default 1) instead of " \
        "spec.compute_groups[0].replicas (#{workload_instances}). Use opsd scale to align both fields."
    end

    def primary_node
      nodes.first
    end

    def primary_compute_entry
      primary_compute_group || primary_node
    end

    def primary_database
      databases.first
    end

    def primary_database_config
      value = primary_database&.fetch("config", nil)
      value.is_a?(Hash) ? value : {}
    end

    def primary_cache
      caches.first
    end

    def primary_cache_config
      value = primary_cache&.fetch("config", nil)
      value.is_a?(Hash) ? value : {}
    end

    def primary_public_load_balancer
      attached_ids = Array(primary_compute_group&.fetch("attach_to", nil))
      return nil if attached_ids.empty?

      load_balancers.find do |entry|
        entry.is_a?(Hash) &&
          entry["visibility"] == "public" &&
          attached_ids.include?(entry["id"])
      end
    end

    def primary_object_storage
      object_storage.first
    end

    def primary_object_storage_config
      value = primary_object_storage&.fetch("config", nil)
      value.is_a?(Hash) ? value : {}
    end

    def primary_public_cdn_endpoint
      cdn_endpoints.find { |entry| entry.is_a?(Hash) && entry["visibility"] == "public" }
    end

    def primary_cdn_config
      value = primary_public_cdn_endpoint&.fetch("config", nil)
      value.is_a?(Hash) ? value : {}
    end

    def primary_exposure_source
      compute_exposure = primary_compute_entry.is_a?(Hash) ? primary_compute_entry["exposure"] : nil
      return compute_exposure if compute_exposure.is_a?(Hash)

      load_balancer = primary_public_load_balancer
      if load_balancer.is_a?(Hash)
        return {
          "public" => true,
          "dns" => load_balancer["dns"]
        }
      end

      cdn_endpoint = primary_public_cdn_endpoint
      if cdn_endpoint.is_a?(Hash)
        return {
          "public" => true,
          "dns" => cdn_endpoint["dns"]
        }
      end

      nil
    end

    def exposure_public?
      source = primary_exposure_source
      source.is_a?(Hash) ? source.fetch("public", true) : false
    end

    def exposure_dns
      source = primary_exposure_source
      dns = source.is_a?(Hash) ? source["dns"] : nil
      dns.is_a?(Hash) ? dns : {}
    end

    def delivery
      compute = primary_compute_entry
      value = compute.is_a?(Hash) ? compute["delivery"] : nil
      value.is_a?(Hash) ? value : {}
    end

    def gitops_repository
      return nil unless delivery["mode"] == "gitops"

      source = delivery["source"]
      github = source.is_a?(Hash) ? source["github"] : nil
      return nil unless github.is_a?(Hash)
      repository_url = gitops_repository_url_value(github)
      return nil unless repository_url

      {
        "repository_url" => repository_url,
        "revision" => github.fetch("revision", github.fetch("branch", "main")),
        "environment_path" => github.fetch("environment_path", legacy_gitops_source?(github) ? "." : nil)
      }
    end

    def layers
      value = spec["layers"]
      value.is_a?(Hash) ? value : {}
    end

    def kubernetes_layer_plan
      KUBERNETES_LAYERS.map do |definition|
        config = layers[definition["id"]] || {}
        definition.merge(
          "enabled" => config.fetch("enabled", definition["default_enabled"]),
          "components" => config.fetch("components", {})
        ).reject { |key, _| key == "default_enabled" }
      end
    end

    def kubernetes_layer_plan_data
      repository = gitops_repository
      return {} unless repository

      { "gitops" => { "repository" => repository } }
    end

    def self.deep_merge(*maps)
      maps.compact.reduce({}) do |merged, map|
        map.each_with_object(merged) do |(key, value), result|
          result[key] = if result[key].is_a?(Hash) && value.is_a?(Hash)
                          deep_merge(result[key], value)
                        else
                          value
                        end
        end
      end
    end

    def kubernetes_component_values(layer:, component:, module_defaults: {}, provider_defaults: {})
      layer_config = layers.fetch(layer.to_s, {})
      component_config = layer_config.fetch("components", {}).fetch(component.to_s, {})
      component_values(component_config, module_defaults, provider_defaults)
    end

    def kubernetes_component_enabled?(layer:, component:)
      layers.fetch(layer.to_s, {}).fetch("components", {}).fetch(component.to_s, {}).fetch("enabled", false) == true
    end

    def kubernetes_gateway_profile_enabled?(profile:)
      kubernetes_gateway_values.fetch(profile.to_s, {}).fetch("enabled", false) == true
    end

    def kubernetes_gateway_values
      kubernetes_component_values(layer: "infrastructure", component: "gateway-api")
    end

    def kubernetes_external_dns_values
      kubernetes_component_values(layer: "infrastructure", component: "external-dns")
    end

    def kubernetes_external_secrets_enabled?
      kubernetes_component_enabled?(layer: "infrastructure", component: "external-secrets")
    end

    private

    # Validation also reads partially formed components. Shape errors are reported separately.
    def component_values(component, *defaults)
      overrides = component["provider_overrides"]
      override = overrides[provider.to_s] if overrides.is_a?(Hash)
      values = component["values"]
      provider_values = override["values"] if override.is_a?(Hash)
      Manifest.deep_merge(*defaults, values.is_a?(Hash) ? values : {}, provider_values.is_a?(Hash) ? provider_values : {})
    end

    def validate_v2_manifest
      errors = []
      if !blank?(provider) && !@supported_providers.include?(provider)
        errors << "spec.provider must be one of: #{@supported_providers.join(', ')}"
      end
      errors.concat(validate_v2_layers(spec["layers"])) if spec.key?("layers")

      validate_security_egress(spec["security"], "spec.security", errors)
      %w[compute_groups nodes].each do |section|
        next unless spec[section].is_a?(Array)

        spec[section].each_with_index do |entry, index|
          next unless entry.is_a?(Hash)

          validate_security_egress(entry["security"], "spec.#{section}[#{index}].security", errors)
        end
      end

      modules = origin["modules"]
      if modules.is_a?(Hash) && !(modules["commit"].is_a?(String) && modules["commit"].match?(GIT_COMMIT_PATTERN))
        errors << "spec.origin.modules.commit must be a full Git commit SHA"
      end
      return errors unless RESOURCE_SECTIONS.all? { |section| spec[section].is_a?(Array) }

      node_ids = resource_ids(nodes)
      %w[compute_groups nodes].each do |section|
        spec[section].each_with_index do |entry, index|
          prefix = "spec.#{section}[#{index}]"
          errors.concat(validate_v2_compute_like(entry, prefix:, require_replicas: section == "compute_groups", node_ids:))
        end
      end
      errors.concat(validate_v2_load_balancers(load_balancers))
      errors.concat(validate_storage("object_storage"))
      errors.concat(validate_storage("cdn_endpoints"))
      errors.concat(validate_v2_references)
      errors
    end

    def validate_v2_compute_like(entry, prefix:, require_replicas:, node_ids:)
      return ["#{prefix} must be a mapping"] unless entry.is_a?(Hash)

      errors = []
      if entry["delivery"].is_a?(Hash)
        errors.concat(validate_v2_gitops_delivery(entry["delivery"], "#{prefix}.delivery")) if entry["type"] == "cluster"
      end

      if entry["exposure"].is_a?(Hash) && entry["exposure"].key?("reserved_ip")
        reserved_ip = entry["exposure"]["reserved_ip"]
        errors << "#{prefix}.exposure.reserved_ip must be true or false" unless [true, false].include?(reserved_ip)
        if reserved_ip == true
          errors << "#{prefix}.exposure.reserved_ip is supported only for droplet resources" unless family == "droplet"
          errors << "#{prefix}.exposure.reserved_ip requires exposure.public=true" unless entry["exposure"]["public"] == true
          errors << "#{prefix}.exposure.reserved_ip requires replicas=1" if require_replicas && entry["replicas"] != 1
        end
      end

      if entry["exposure"].is_a?(Hash)
        dns = entry["exposure"]["dns"]
        errors.concat(validate_v2_dns_settings(dns, "#{prefix}.exposure.dns", allow_target_ref: true, node_ids:))
        if family == "droplet" && entry["exposure"]["public"] == true
          errors << "#{prefix}.exposure.ports is required when exposure.public is true" if blank?(entry["exposure"]["ports"])
          errors.concat(validate_v2_public_ingress_ports(entry["exposure"]["ports"], "#{prefix}.exposure.ports"))
        elsif entry["exposure"].key?("ports")
          errors.concat(validate_v2_public_ingress_ports(entry["exposure"]["ports"], "#{prefix}.exposure.ports"))
        end
      end

      errors
    end

    def validate_v2_gitops_delivery(delivery, prefix)
      return [] unless delivery["mode"] == "gitops"

      errors = []
      source = delivery["source"]
      unless source.is_a?(Hash)
        return ["#{prefix}.source must be a mapping for GitOps delivery"]
      end
      return ["#{prefix}.source.mode must be github for GitOps delivery"] unless source["mode"] == "github"

      github = source["github"]
      unless github.is_a?(Hash)
        return ["#{prefix}.source.github must be a mapping for GitOps delivery"]
      end

      github.each_key do |key|
        errors << "#{prefix}.source.github.#{key} is not supported" unless %w[repository_url revision environment_path repository branch].include?(key.to_s)
      end

      url = gitops_repository_url_value(github)
      if legacy_gitops_source?(github) && !github.key?("repository_url")
        # Only the unedited provider scaffold may omit a resolvable repository.
        if url.nil? && github["repository"] != "replace-with-your-github-repository"
          errors << "#{prefix}.source.github.repository must be in owner/repository format"
        end
      elsif !gitops_repository_url?(url)
        errors << "#{prefix}.source.github.repository_url must be a valid HTTPS or SSH URL without embedded credentials"
      end

      revision = github.fetch("revision", github.fetch("branch", "main"))
      if !revision.is_a?(String) || revision.strip.empty?
        errors << "#{prefix}.source.github.revision must be a non-empty string"
      end

      path = github.fetch("environment_path", legacy_gitops_source?(github) ? "." : nil)
      errors << "#{prefix}.source.github.environment_path must be a safe relative path" unless safe_gitops_path?(path)

      errors
    end

    def gitops_repository_url_value(github)
      return github["repository_url"] if github.key?("repository_url")

      repository = github["repository"]
      return unless repository.is_a?(String) && repository.match?(/\A[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\z/)

      "https://github.com/#{repository}.git"
    end

    def legacy_gitops_source?(github)
      github.key?("repository") || github.key?("branch")
    end

    def gitops_repository_url?(value)
      return false unless non_empty_string?(value)

      uri = URI.parse(value)
      return false unless %w[https ssh].include?(uri.scheme) && !uri.host.to_s.empty?
      return false if uri.query || uri.fragment
      return false if uri.scheme == "https" && uri.userinfo
      return false if uri.scheme == "ssh" && uri.password

      !uri.path.to_s.empty? && uri.path != "/"
    rescue URI::InvalidURIError
      false
    end

    def safe_gitops_path?(value)
      return false unless non_empty_string?(value)
      return true if value == "."

      segments = value.split("/", -1)
      !value.start_with?("/") && segments.none? { |segment| segment.empty? || segment == ".." }
    end

    def validate_v2_public_ingress_ports(ports, prefix)
      return ["#{prefix} must be an array"] unless ports.is_a?(Array)
      return ["#{prefix} must not be empty when set"] if ports.empty?

      ports.each_with_index.flat_map do |port, index|
        port_prefix = "#{prefix}[#{index}]"
        positive_integer?(port) ? [] : ["#{port_prefix} must be a positive integer"]
      end
    end

    def validate_storage(section)
      spec[section].each_with_index.flat_map do |entry, index|
        prefix = "spec.#{section}[#{index}]"
        next ["#{prefix} must be a mapping"] unless entry.is_a?(Hash)

        errors = []
        unless %w[public private].include?(entry["visibility"])
          errors << "#{prefix}.visibility must be one of: public, private"
        end
        if section == "cdn_endpoints"
          errors.concat(validate_v2_dns_settings(entry["dns"], "#{prefix}.dns"))
        elsif entry["config"].is_a?(Hash)
          errors.concat(validate_v2_object_storage_config(entry["config"], "#{prefix}.config"))
        end
        errors
      end
    end

    def validate_v2_object_storage_config(config, prefix)
      return ["#{prefix} must be a mapping"] unless config.is_a?(Hash)

      errors = []
      allowed_keys = %w[acl force_destroy versioning_enabled]
      config.each_key do |key|
        errors << "#{prefix}.#{key} is not supported" unless allowed_keys.include?(key.to_s)
      end
      if config.key?("acl") && !%w[private public-read].include?(config["acl"])
        errors << "#{prefix}.acl must be one of: private, public-read"
      end
      %w[force_destroy versioning_enabled].each do |key|
        errors << "#{prefix}.#{key} must be a boolean" if config.key?(key) && ![true, false].include?(config[key])
      end
      errors
    end

    def resource_ids(entries)
      entries.filter_map { |entry| entry["id"] if entry.is_a?(Hash) && !blank?(entry["id"]) }
    end

    def validate_v2_references
      errors = []
      all_ids = Hash.new(0)
      RESOURCE_SECTIONS.each do |section|
        spec[section].each do |entry|
          all_ids[entry["id"]] += 1 if entry.is_a?(Hash) && !blank?(entry["id"])
        end
      end
      all_ids.each do |id, count|
        errors << "resource id=#{id} is defined more than once in v2 manifest" if count > 1
      end

      load_balancer_ids = resource_ids(load_balancers)
      %w[compute_groups nodes].each do |section|
        spec[section].each_with_index do |entry, index|
          next unless entry.is_a?(Hash)

          if section == "compute_groups"
            Array(entry["attach_to"]).each do |target|
              errors << "spec.compute_groups[#{index}].attach_to references unknown load_balancer=#{target}" unless load_balancer_ids.include?(target)
            end
          end
          Array(entry["links"]).each do |target|
            errors << "spec.#{section}[#{index}].links references unknown target=#{target}" unless all_ids.key?(target)
          end
        end
      end

      object_storage_ids = resource_ids(object_storage)
      cdn_endpoints.each_with_index do |endpoint, index|
        next unless endpoint.is_a?(Hash)

        origin = endpoint["origin"]
        unless blank?(origin) || object_storage_ids.include?(origin)
          errors << "spec.cdn_endpoints[#{index}].origin references unknown object_storage=#{origin}"
        end
      end

      errors
    end

    def region_errors
      return [] unless provider == "digitalocean" && region.is_a?(String)

      choices = DigitalOceanRegions.choices
      return [] if choices.include?(region)

      ["metadata.region must be a known DigitalOcean region. Choose from #{choices.join(', ')} " \
       "or add a confirmed new region to #{DigitalOceanRegions::EXTRA}."]
    end

    def doks_name_errors
      names = { "metadata.name" => metadata_name,
                "spec.compute_groups[0].config.node_pool_name" => primary_kubernetes_config["node_pool_name"] }
      names.filter_map do |path, value|
        next unless value.is_a?(String)
        next if DOKS_NAME_PATTERN.match?(value)

        "#{path} must use lowercase letters, digits and internal hyphens, e.g. acme-prod-1"
      end
    end

    def validate_doks_config
      config = primary_kubernetes_config
      prefix = "spec.compute_groups[0].config"
      errors = doks_name_errors
      errors.concat(validate_doks_subnets(config, prefix))
      if config["node_auto_scale"] == true
        minimum, maximum = Manifest.doks_node_bounds(config)
        # The schema reports invalid types separately.
        if minimum.is_a?(Integer) && maximum.is_a?(Integer) && minimum > maximum
          errors << "#{prefix}.node_min_nodes (#{minimum}) must not exceed #{prefix}.node_max_nodes (#{maximum})"
        end
      end

      if config["create_vpc"] == false && !VPC_UUID_PATTERN.match?(config["vpc_uuid"].to_s)
        errors << "#{prefix}.vpc_uuid must be an existing VPC UUID when #{prefix}.create_vpc is false"
      end
      errors
    end

    def validate_provider_v2_scope
      return [] if @profile_catalog.empty?

      errors = []
      %w[compute_groups nodes databases caches object_storage].each do |section|
        Array(spec[section]).each_with_index do |entry, index|
          next unless entry.is_a?(Hash)

          profiles, label = profiles_for(section, entry)
          errors.concat(validate_profile_allowed("spec.#{section}[#{index}]", entry["profile"], profiles, label))
        end
      end
      errors
    end

    def profiles_for(section, entry)
      case section
      when "compute_groups", "nodes"
        type = entry["type"].to_s
        family = COMPUTE_FAMILIES.fetch(type, type)
        [allowed_profiles("compute", family), type == "cluster" ? "kubernetes" : type]
      when "databases", "caches"
        [allowed_profiles(section, entry["engine"]), section.delete_suffix("s")]
      when "object_storage"
        [allowed_profiles(section, "spaces"), "object storage"]
      end
    end

    def allowed_profiles(section_key, engine)
      section = @profile_catalog[section_key]
      return [] unless section.is_a?(Hash)

      Array(section[engine.to_s])
    end

    def validate_profile_allowed(prefix, profile, allowed_profiles, label)
      return [] if allowed_profiles.empty?
      return [] if allowed_profiles.include?(profile)

      ["#{prefix}.profile=#{profile} is not a supported DigitalOcean #{label} profile. Use one of: #{allowed_profiles.join(', ')}"]
    end

    def workload_kind_for(compute)
      return nil unless compute.is_a?(Hash)

      case compute["type"]
      when "vm" then "vm-service"
      when "service" then "service"
      when "static-site" then "static-site"
      when "cluster" then "cluster-service"
      else compute["type"]
      end
    end

    def workload_topology_for(compute)
      return nil unless compute.is_a?(Hash)

      case compute["type"]
      when "vm"
        Array(compute["attach_to"]).empty? ? "single" : "load-balanced"
      when "service", "static-site"
        "platform-service"
      when "cluster"
        "cluster"
      else
        nil
      end
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end

    def non_empty_string?(value)
      value.is_a?(String) && !value.strip.empty?
    end

    def validate_security_egress(value, path, errors)
      return if value.nil?

      unless value.is_a?(Hash)
        errors << "#{path} must be a mapping"
        return
      end

      egress = value["egress"]
      if value.key?("egress") && !egress.is_a?(Hash)
        errors << "#{path}.egress must be a mapping"
        return
      end

      return unless egress.is_a?(Hash)

      errors << "#{path}.egress.preset is required" if blank?(egress["preset"])
      if !blank?(egress["preset"]) && !SUPPORTED_EGRESS_PRESETS.include?(egress["preset"].to_s)
        errors << "#{path}.egress.preset must be one of: #{SUPPORTED_EGRESS_PRESETS.join(', ')}"
      end
    end

    def positive_integer?(value)
      value.is_a?(Integer) && value >= 1
    end
  end
end
