# frozen_string_literal: true

require "uri"

require_relative "destroy_protection"

require_relative "manifest/layer_validation"
require_relative "manifest/network_validation"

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
    GIT_COMMIT_PATTERN = /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/i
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
      errors = []

      errors << "root document must be a YAML mapping" unless data.is_a?(Hash)
      raise ValidationError.new(errors) unless errors.empty?

      errors.concat(validate_common)
      if data["spec"].is_a?(Hash)
        errors.concat(validate_v2_manifest)
        errors.concat(validate_provider_v2_scope)
        errors.concat(DestroyProtection.new(self).unsupported_fields)
      end

      raise ValidationError.new(errors) unless errors.empty?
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
      deep_merge(*defaults, values.is_a?(Hash) ? values : {}, provider_values.is_a?(Hash) ? provider_values : {})
    end

    def validate_common
      errors = []

      errors << "apiVersion must be opsd.io/v2alpha1" unless api_version == "opsd.io/v2alpha1"
      errors << "kind must be Environment" unless data["kind"] == "Environment"
      if data["metadata"].is_a?(Hash)
        errors.concat(required_fields(data["metadata"], "metadata", %w[name environment region]))
        errors.concat(metadata_errors(data["metadata"], "metadata"))
      else
        errors << "metadata must be a mapping"
      end
      errors << "spec is required" unless data["spec"].is_a?(Hash)
      errors << "spec.provider is required" if blank?(provider)
      if !blank?(provider) && !@supported_providers.include?(provider)
        errors << "spec.provider must be one of: #{@supported_providers.join(', ')}"
      end

      errors
    end

    def validate_v2_manifest
      errors = []
      errors << "metadata.tags must be an array" unless dig("metadata", "tags").is_a?(Array)
      errors << "metadata.labels must be a mapping" unless dig("metadata", "labels").is_a?(Hash)
      errors << "spec.origin is required" unless spec["origin"].is_a?(Hash)
      errors << "spec.defaults must be a mapping" if spec.key?("defaults") && !spec["defaults"].is_a?(Hash)

      invalid_sections = RESOURCE_SECTIONS.reject { |section| spec[section].is_a?(Array) }
      invalid_sections.each { |section| errors << "spec.#{section} must be an array" }
      errors << "spec.policies must be a mapping" if spec.key?("policies") && !spec["policies"].is_a?(Hash)
      errors.concat(validate_v2_layers(spec["layers"])) if spec.key?("layers")
      errors << "spec.security must be a mapping" if spec.key?("security") && !spec["security"].is_a?(Hash)

      validate_security_egress(spec["security"], "spec.security", errors)
      %w[compute_groups nodes].each do |section|
        next unless spec[section].is_a?(Array)

        spec[section].each_with_index do |entry, index|
          next unless entry.is_a?(Hash)

          validate_security_egress(entry["security"], "spec.#{section}[#{index}].security", errors)
        end
      end

      errors.concat(validate_origin(origin)) if spec["origin"].is_a?(Hash)
      return errors unless invalid_sections.empty?

      node_ids = resource_ids(nodes)
      %w[compute_groups nodes].each do |section|
        spec[section].each_with_index do |entry, index|
          prefix = "spec.#{section}[#{index}]"
          errors.concat(validate_v2_compute_like(entry, prefix:, require_replicas: section == "compute_groups", node_ids:))
        end
      end
      errors.concat(validate_services("databases", %w[database_name app_user_name]))
      errors.concat(validate_services("caches", %w[eviction_policy]))
      errors.concat(validate_v2_load_balancers(load_balancers))
      errors.concat(validate_storage("object_storage", %w[id profile visibility]))
      errors.concat(validate_storage("cdn_endpoints", %w[id origin visibility]))
      errors.concat(validate_v2_references)
      errors
    end

    def validate_origin(origin)
      errors = []
      errors.concat(required_fields(origin, "spec.origin", %w[blueprint variant family stack]))
      modules = origin["modules"]
      return errors << "spec.origin.modules is required" unless modules.is_a?(Hash)

      %w[repo version commit].each do |key|
        errors << "spec.origin.modules.#{key} is required" if blank?(modules[key])
      end
      %w[repo version].each do |key|
        errors << "spec.origin.modules.#{key} must be a non-empty string" unless non_empty_string?(modules[key])
      end
      errors << "spec.origin.modules.commit must be a full Git commit SHA" unless modules["commit"].is_a?(String) && modules["commit"].match?(GIT_COMMIT_PATTERN)
      errors
    end

    def validate_v2_compute_like(entry, prefix:, require_replicas:, node_ids:)
      return ["#{prefix} must be a mapping"] unless entry.is_a?(Hash)

      errors = required_fields(entry, prefix, %w[id type role profile])

      if require_replicas
        errors << "#{prefix}.replicas is required" unless positive_integer?(entry["replicas"])
      elsif entry.key?("replicas") && !positive_integer?(entry["replicas"])
        errors << "#{prefix}.replicas must be a positive integer when set"
      end

      %w[attach_to links].each do |key|
        errors << "#{prefix}.#{key} must be an array" if entry.key?(key) && !entry[key].is_a?(Array)
      end
      %w[network delivery metadata exposure].each do |key|
        errors << "#{prefix}.#{key} must be a mapping" if entry.key?(key) && !entry[key].is_a?(Hash)
      end
      errors.concat(validate_v2_resource_lifecycle(entry["lifecycle"], "#{prefix}.lifecycle")) if entry.key?("lifecycle")
      errors.concat(validate_v2_kubernetes_config(entry["config"], "#{prefix}.config")) if entry["type"] == "cluster" && entry.key?("config")

      if entry["metadata"].is_a?(Hash)
        errors.concat(metadata_errors(entry["metadata"], "#{prefix}.metadata"))
        errors << "#{prefix}.metadata.tags must be an array" if entry["metadata"].key?("tags") && !entry["metadata"]["tags"].is_a?(Array)
        errors << "#{prefix}.metadata.labels must be a mapping" if entry["metadata"].key?("labels") && !entry["metadata"]["labels"].is_a?(Hash)
      end

      if entry["delivery"].is_a?(Hash)
        errors.concat(validate_v2_gitops_delivery(entry["delivery"], "#{prefix}.delivery")) if entry["type"] == "cluster"
        bootstrap = entry["delivery"]["bootstrap"]
        if entry["delivery"].key?("bootstrap") && !bootstrap.is_a?(Hash)
          errors << "#{prefix}.delivery.bootstrap must be a mapping"
        elsif bootstrap.is_a?(Hash)
          user_data = bootstrap["user_data"]
          errors << "#{prefix}.delivery.bootstrap.user_data must be a string" if bootstrap.key?("user_data") && !user_data.is_a?(String)
          errors << "#{prefix}.delivery.bootstrap.ssh_keys must be an array" if bootstrap.key?("ssh_keys") && !bootstrap["ssh_keys"].is_a?(Array)
          errors << "#{prefix}.delivery.bootstrap.ssh_authorized_keys must be an array" if bootstrap.key?("ssh_authorized_keys") && !bootstrap["ssh_authorized_keys"].is_a?(Array)
        end
      end

      if entry["exposure"].is_a?(Hash) && entry["exposure"].key?("public") && ![true, false].include?(entry["exposure"]["public"])
        errors << "#{prefix}.exposure.public must be true or false"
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

      if legacy_gitops_source?(github) && !github.key?("repository_url") && gitops_repository_url_value(github).nil?
        # Older provider blueprints use replacement placeholders; keep those scaffolds valid without rendering them as repository URLs.
        return errors
      end

      url = gitops_repository_url_value(github)
      errors << "#{prefix}.source.github.repository_url must be a valid HTTPS or SSH URL without embedded credentials" unless gitops_repository_url?(url)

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

    def validate_v2_resource_lifecycle(lifecycle, prefix)
      return ["#{prefix} must be a mapping"] unless lifecycle.is_a?(Hash)

      errors = []
      lifecycle.each_key do |key|
        errors << "#{prefix}.#{key} is not supported" unless key.to_s == "prevent_destroy"
      end
      if lifecycle.key?("prevent_destroy") && ![true, false].include?(lifecycle["prevent_destroy"])
        errors << "#{prefix}.prevent_destroy must be a boolean"
      end
      errors
    end

    def validate_v2_kubernetes_config(config, prefix)
      return ["#{prefix} must be a mapping"] unless config.is_a?(Hash)

      errors = []
      allowed_keys = %w[kubernetes_version auto_upgrade surge_upgrade ha create_vpc vpc_uuid vpc_ip_range cluster_subnet service_subnet node_pool_name node_size node_count node_auto_scale node_min_nodes node_max_nodes node_tags node_labels maintenance_day maintenance_start_time maintenance_duration]
      config.each_key do |key|
        errors << "#{prefix}.#{key} is not supported" unless allowed_keys.include?(key.to_s)
      end
      %w[kubernetes_version vpc_uuid vpc_ip_range cluster_subnet service_subnet node_pool_name node_size maintenance_day maintenance_start_time].each do |key|
        errors << "#{prefix}.#{key} must be a non-empty string" if config.key?(key) && !non_empty_string?(config[key])
      end
      %w[auto_upgrade surge_upgrade ha create_vpc node_auto_scale].each do |key|
        errors << "#{prefix}.#{key} must be a boolean" if config.key?(key) && ![true, false].include?(config[key])
      end
      %w[node_count node_min_nodes node_max_nodes].each do |key|
        errors << "#{prefix}.#{key} must be a positive integer" if config.key?(key) && !positive_integer?(config[key])
      end
      errors.concat(metadata_errors(config, prefix, "node_"))
      errors << "#{prefix}.node_tags must be an array" if config.key?("node_tags") && !config["node_tags"].is_a?(Array)
      errors << "#{prefix}.node_labels must be a mapping" if config.key?("node_labels") && !config["node_labels"].is_a?(Hash)
      if config.key?("maintenance_duration") && (!config["maintenance_duration"].is_a?(Numeric) || config["maintenance_duration"] <= 0)
        errors << "#{prefix}.maintenance_duration must be a positive number"
      end
      errors
    end

    def validate_v2_public_ingress_ports(ports, prefix)
      return ["#{prefix} must be an array"] unless ports.is_a?(Array)
      return ["#{prefix} must not be empty when set"] if ports.empty?

      ports.each_with_index.flat_map do |port, index|
        port_prefix = "#{prefix}[#{index}]"
        positive_integer?(port) ? [] : ["#{port_prefix} must be a positive integer"]
      end
    end

    def validate_services(section, string_keys)
      spec[section].each_with_index.flat_map do |entry, index|
        prefix = "spec.#{section}[#{index}]"
        next ["#{prefix} must be a mapping"] unless entry.is_a?(Hash)

        errors = required_fields(entry, prefix, %w[id engine profile])
        errors.concat(validate_v2_resource_lifecycle(entry["lifecycle"], "#{prefix}.lifecycle")) if entry.key?("lifecycle")
        if entry.key?("config")
          errors.concat(validate_service_config(entry["config"], "#{prefix}.config", "node_count", string_keys))
        end
        errors
      end
    end

    def required_fields(entry, prefix, keys)
      keys.filter_map do |key|
        next "#{prefix}.#{key} is required" if blank?(entry[key])
        "#{prefix}.#{key} must be a non-empty string" unless non_empty_string?(entry[key])
      end
    end

    def metadata_errors(fields, prefix, name = "")
      errors = []
      tags = fields["#{name}tags"]
      if tags.is_a?(Array)
        tags.each_with_index do |tag, index|
          errors << "#{prefix}.#{name}tags[#{index}] must be a non-empty string" unless non_empty_string?(tag)
        end
      end
      labels = fields["#{name}labels"]
      if labels.is_a?(Hash)
        labels.each do |key, value|
          errors << "#{prefix}.#{name}labels.#{key} must have a non-empty string key" unless non_empty_string?(key)
          errors << "#{prefix}.#{name}labels.#{key} must be a string" unless value.is_a?(String)
        end
      end
      errors
    end

    def validate_service_config(config, prefix, integer_key, string_keys)
      return ["#{prefix} must be a mapping"] unless config.is_a?(Hash)

      errors = []
      config.each_key do |key|
        unless key.to_s == integer_key || string_keys.include?(key.to_s)
          errors << "#{prefix}.#{key} is not supported"
        end
      end
      if config.key?(integer_key) && !positive_integer?(config[integer_key])
        errors << "#{prefix}.#{integer_key} must be a positive integer"
      end
      string_keys.each do |key|
        errors << "#{prefix}.#{key} must be a non-empty string" if config.key?(key) && !non_empty_string?(config[key])
      end
      errors
    end

    def validate_storage(section, required_keys)
      spec[section].each_with_index.flat_map do |entry, index|
        prefix = "spec.#{section}[#{index}]"
        next ["#{prefix} must be a mapping"] unless entry.is_a?(Hash)

        errors = required_fields(entry, prefix, required_keys)
        unless %w[public private].include?(entry["visibility"])
          errors << "#{prefix}.visibility must be one of: public, private"
        end
        errors.concat(validate_v2_resource_lifecycle(entry["lifecycle"], "#{prefix}.lifecycle")) if entry.key?("lifecycle")
        if section == "cdn_endpoints"
          if entry.key?("config")
            errors.concat(validate_service_config(entry["config"], "#{prefix}.config", "ttl", %w[custom_domain certificate_name]))
          end
          errors.concat(validate_v2_dns_settings(entry["dns"], "#{prefix}.dns"))
        elsif entry.key?("config")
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

    def deep_merge(*maps)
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
