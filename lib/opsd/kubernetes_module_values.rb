# frozen_string_literal: true

require_relative "kubernetes_module"

module OPSd
  # Read only files belonging to the selected module revision. The same final
  # mapping is passed to the schema, Helm and any generated GitOps Application.
  class KubernetesModuleValues
    def initialize(metadata, root:)
      @root = Pathname(root).realpath
      @dir = metadata.source_path.dirname
      @id = metadata.data.dig("metadata", "id")
      @spec = metadata.data.fetch("spec")
    end

    def resolve(manifest)
      defaults = mapping(@dir.join(@spec.fetch("defaults")))
      values = defaults
      if manifest
        provider = manifest.provider
        raise "Unsupported provider #{provider}" unless @spec.fetch("supported_providers").include?(provider)

        extension = @root.join("extensions", provider, @id, "values.yaml")
        provider_defaults = extension.exist? || extension.symlink? ? mapping(extension) : {}
        values = if @id == "external-dns"
                   external_dns_values(manifest, defaults, provider_defaults)
                 else
                   manifest.kubernetes_component_values(layer: @spec.fetch("layer"), component: @id,
                                                        module_defaults: defaults, provider_defaults:)
                 end
      end

      if @spec.dig("validation", "mode") == "strict"
        schema = mapping(@dir.join(@spec.fetch("schema")))
        validate_rule!(schema, schema, [])
        errors = Manifest::Structure.new(schema:).errors(values, path: "values")
        raise errors.join("; ") unless errors.empty?
      end
      values
    rescue StandardError => e
      raise "Kubernetes module #{@id}: #{e.message}"
    end

    private

    def mapping(path)
      source = path.realpath
      raise "File outside the module repository: #{path}" unless source.to_s.start_with?("#{@root}/") && source.file?

      value = YAML.safe_load_file(source)
      raise "#{path} must contain a mapping" unless value.is_a?(Hash)

      value
    end

    # ExternalDNS has a manifest-specific API. Validate the chart keys after
    # translation, and preserve provider policy defaults when no policy is set.
    def external_dns_values(manifest, defaults, provider_defaults)
      source = manifest.kubernetes_external_dns_values
      domains = source.fetch("domain_filters")
      token = { "name" => source.fetch("token_secret_name", "digitalocean-dns"), "key" => "access-token" }
      overrides = {
        "domainFilters" => domains,
        "txtOwnerId" => source.fetch("txt_owner_id"),
        "provider" => { "webhook" => { "env" => [
          { "name" => "DO_TOKEN", "valueFrom" => { "secretKeyRef" => token } },
          { "name" => "DO_DOMAIN_FILTER", "value" => domains.join(",") }
        ] } }
      }
      overrides["policy"] = source["policy"] if source.key?("policy")
      Manifest.deep_merge({ "policy" => "upsert-only" }, defaults, provider_defaults, overrides)
    end

    # Reject unsupported assertions even on absent fields. Permissive custom
    # modules bypass this check, official modules cannot opt out.
    KEYWORDS = %w[$schema $defs $ref title description default examples type const enum properties
                  additionalProperties required items minItems maxItems uniqueItems minLength pattern
                  if then else dependentSchemas allOf minimum exclusiveMinimum].freeze

    def validate_rule!(rule, schema, refs)
      return if [true, false].include?(rule)
      raise "Invalid schema rule" unless rule.is_a?(Hash)

      unknown = rule.keys - KEYWORDS
      raise "Unsupported schema keywords: #{unknown.join(', ')}" unless unknown.empty?
      type = rule["type"]
      raise "Unsupported schema type: #{type}" if type && !Manifest::Structure::TYPES.key?(type)

      if (ref = rule["$ref"])
        name = ref.delete_prefix("#/$defs/")
        unless ref.start_with?("#/$defs/") && schema.fetch("$defs", {}).key?(name) && !refs.include?(ref)
          raise "Unsupported, missing or circular schema reference: #{ref}"
        end
        validate_rule!(schema["$defs"][name], schema, refs + [ref])
      end
      %w[properties dependentSchemas].each do |key|
        rule.fetch(key, {}).each_value { |part| validate_rule!(part, schema, refs) }
      end
      %w[additionalProperties items if then else].each do |key|
        validate_rule!(rule[key], schema, refs) if rule.key?(key)
      end
      rule.fetch("allOf", []).each { |part| validate_rule!(part, schema, refs) }
    end
  end
end
