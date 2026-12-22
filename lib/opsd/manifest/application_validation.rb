# frozen_string_literal: true

module OPSd
  class Manifest
    module ApplicationValidation
      WORKLOAD_KEYS = %w[namespace gateway image containerPort servicePort replicaCount env imagePullSecrets resources probes storage].freeze
      REPOSITORY = %r{\A(?:[a-z0-9]+(?:[.-][a-z0-9]+)*(?::[0-9]+)?/)?[a-z0-9]+(?:[._/-][a-z0-9]+)*\z}

      private

      def validate_web_apps(component, prefix)
        return [] unless component.is_a?(Hash) && component["enabled"] == true

        errors = []
        errors << "#{prefix} requires a Kubernetes environment" unless family == "kubernetes"
        values = component_values(component)
        prefix = "#{prefix}.values"
        errors << "#{prefix} supports only workloads" unless (values.keys - ["workloads"]).empty?
        apps = values["workloads"]
        return errors << "#{prefix}.workloads must be a non-empty mapping" unless apps.is_a?(Hash) && !apps.empty?

        routes = []
        apps.each do |name, app|
          path = "#{prefix}.workloads.#{name}"
          errors << "#{path} must have a valid Service and Helm release name" unless valid_release_name?(name)
          errors.concat(validate_workload(app, path, routes))
        end
        errors
      end

      def valid_release_name?(name)
        name.is_a?(String) && name.length <= 53 && name.match?(/\A[a-z](?:[-a-z0-9]*[a-z0-9])?\z/)
      end

      def valid_label?(name)
        valid_kubernetes_name?(name) && name.size <= 63
      end

      def validate_workload(app, path, routes)
        return ["#{path} must be a mapping"] unless app.is_a?(Hash)

        errors = (app.keys - WORKLOAD_KEYS).map { |key| "#{path}.#{key} is not supported" }
        errors << "#{path}.namespace must be a DNS label" unless valid_label?(app.fetch("namespace", "default"))
        unless valid_image?(app["image"])
          errors << "#{path}.image requires a repository and exactly one explicit tag (except latest) or sha256 digest"
        end
        unless valid_pull_secrets?(app.fetch("imagePullSecrets", []))
          errors << "#{path}.imagePullSecrets must list unique existing Secret names"
        end
        errors.concat(validate_workload_ports_and_count(app, path))
        errors.concat(validate_workload_env(app.fetch("env", {}), path))
        errors.concat(validate_workload_route(app["gateway"], path, routes)) if app.key?("gateway")
        errors
      end

      def valid_image?(image)
        return false unless image.is_a?(Hash) && image.size == 2 && image["repository"].is_a?(String) && REPOSITORY.match?(image["repository"])

        tag = image["tag"]
        digest = image["digest"]
        return tag != "latest" && tag.match?(/\A\w[\w.-]{0,127}\z/) if tag.is_a?(String)

        digest.is_a?(String) && digest.match?(/\Asha256:[0-9a-f]{64}\z/)
      end

      def valid_pull_secrets?(pulls)
        pulls.is_a?(Array) && pulls.uniq == pulls && pulls.all? { |name| valid_label?(name) }
      end

      def validate_workload_ports_and_count(app, path)
        errors = []
        %w[containerPort servicePort].each do |key|
          next if key == "servicePort" && !app.key?(key)

          errors << "#{path}.#{key} must be a port number (1-65535)" unless app[key].is_a?(Integer) && app[key].between?(1, 65_535)
        end
        replicas = app.fetch("replicaCount", 1)
        errors << "#{path}.replicaCount must be a positive integer" unless replicas.is_a?(Integer) && replicas.positive?
        errors << "#{path}.storage requires one replica" if app["storage"] && replicas != 1
        errors
      end

      def validate_workload_env(env, path)
        return ["#{path}.env must be a mapping"] unless env.is_a?(Hash)

        errors = []
        env.each do |key, value|
          errors << "#{path}.env has an invalid variable name" unless key.is_a?(String) && key.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
          next if value.is_a?(String) || valid_env_reference?(value)

          errors << "#{path}.env.#{key} must be a string or a Secret or ConfigMap key reference"
        end
        errors
      end

      def valid_env_reference?(value)
        return false unless value.is_a?(Hash) && value.size == 1 && %w[configMapKeyRef secretKeyRef].include?(value.keys.first)

        ref = value.values.first
        ref.is_a?(Hash) && ref.size == 2 && valid_label?(ref["name"]) &&
          ref["key"].is_a?(String) && ref["key"].match?(/\A[-a-zA-Z0-9_.]{1,253}\z/)
      end

      def validate_workload_route(profile, path, routes)
        errors = []
        host = workload_gateway_host(profile)
        unless %w[public private].include?(profile) && valid_dns_name?(host) && !host.start_with?("*.")
          errors << "#{path}.gateway requires an enabled public or private Gateway with an exact HTTPS hostname"
        end
        errors << "#{path}.gateway is already assigned to another workload" if routes.include?(profile)
        routes << profile
        errors
      end

      def workload_gateway_host(profile)
        infrastructure = layers["infrastructure"]
        components = infrastructure["components"] if infrastructure.is_a?(Hash)
        gateway = components["gateway-api"] if components.is_a?(Hash)
        return unless gateway.is_a?(Hash) && gateway["enabled"] == true

        listener = component_values(gateway)[profile]
        listener["hostname"] if listener.is_a?(Hash) && listener["enabled"] == true
      end
    end
  end
end
