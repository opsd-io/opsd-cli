# frozen_string_literal: true

require "pathname"
require "fileutils"
require "yaml"
require "erb"

require_relative "composer_store"
require_relative "deployment_help"
require_relative "manifest"
require_relative "render_output"
require_relative "managed_output"
require_relative "module_sources"
require_relative "kubernetes_layer_renderer"
require_relative "render_provider_catalog"
require_relative "doks_capabilities"

module OPSd
  class Renderer
    def initialize(app_root:, workspace_root:, render_provider_catalog: nil)
      @app_root = Pathname(app_root)
      @workspace_root = Pathname(workspace_root)
      @render_provider_catalog = render_provider_catalog || RenderProviderCatalog.new
    end

    def render(manifest, output_dir, module_lock: nil, module_source: nil, source_lock: module_lock, lock_update: nil)
      provider = @render_provider_catalog.provider(manifest.provider)
      ensure_provider_supported!(provider, manifest)

      scenario_id = scenario_id_for(manifest)
      manifest.validate_doks_names!
      DoksCapabilities.validate!(manifest)
      protection = DestroyProtection.new(manifest)
      protection.verify!(@workspace_root, source: module_source, pin: module_lock&.fetch("provider_modules", nil))
      if module_source && !protection.requests.empty?
        # Keep the protected source tied to the exact revision checked above, even for moving tags.
        module_source = module_source.merge(version: module_source[:commit] || module_source["commit"])
      end

      RenderOutput.publish(output_dir, lock_update:) do |output_path|
        generate_scenario(output_path, manifest, scenario_id, provider:, module_source:, destination: output_dir)
        KubernetesLayerRenderer.new(workspace_root: @workspace_root).render(output_path, manifest)
        generate_bastion_handoff(output_path, manifest) if manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "bastion")

        # Keep credentials in the environment. Entries in this file override TF_VAR inputs.
        tfvars_path = output_path.join("opsd.auto.tfvars")
        tfvars_path.write(render_kubernetes_tfvars(manifest))

        manifest_path = output_path.join("opsd.manifest.yaml")
        manifest_path.write(YAML.dump(manifest.data))

        unless module_lock.nil?
          lock_path = output_path.join("opsd.lock.yaml")
          lock_path.write(YAML.dump(module_lock))
        end

        yield output_path if block_given?
        if module_lock && module_source
          verify_module_sources!(output_path.join("main.tf").read, module_lock.fetch("provider_modules"), module_source, output_dir)
        end
        ManagedOutput.new(output_path).record(manifest, source_lock)
      end
      scenario_id
    end

    private

    def verify_module_sources!(content, pin, source, output_dir)
      local = source[:synced] || source["synced"]
      root = @workspace_root.join("modules", pin.fetch("provider")).relative_path_from(Pathname(output_dir).expand_path) if local
      sources = ModuleSources.new(pin)
      sources.transform(content) do |value, path|
        expected = local ? "#{root}/#{path}" : "git::#{sources.repo}//#{path}?ref=#{source[:version] || source['version']}"
        raise "Unexpected module source in main.tf for opsd.lock.yaml" unless value == expected

        value
      end
    end

    def ensure_provider_supported!(provider, manifest)
      return if provider

      available = @render_provider_catalog.supported_provider_names
      if available.empty?
        raise "Render currently supports no providers yet. Manifest provider: #{manifest.provider || 'unset'}"
      end

      if available.length == 1
        raise "Render currently supports only provider=#{available.first}. Manifest provider: #{manifest.provider || 'unset'}"
      end

      raise "Render currently supports providers: #{available.join(', ')}. Manifest provider: #{manifest.provider || 'unset'}"
    end

    def scenario_id_for(manifest)
      unless manifest.family == "kubernetes"
        raise "Unsupported family for the current provider catalog: #{manifest.family}"
      end
      return "kubernetes-foundation" if blank?(manifest.composer_stack)

      scenario_id = composer_store.scenario_for_stack(provider: manifest.provider, id: manifest.composer_stack)
      raise "Composer stack not found for provider=#{manifest.provider}: #{manifest.composer_stack}" if scenario_id.nil?

      scenario_id
    end

    def generate_scenario(output_path, manifest, scenario_id, provider:, module_source:, destination:)
      output_path.mkpath

      unless scenario_id == "kubernetes-foundation"
        raise "No composer generator implemented for scenario: #{scenario_id}"
      end

      template_root = @app_root.join("composer", provider.template_namespace, "templates", scenario_id)
      module_package_root = @workspace_root.join("modules", provider.module_namespace).to_s

      main_tf = ERB.new(template_root.join("main.tf.erb").read, trim_mode: "-").result(binding)
      main_tf = externalize_module_sources(main_tf, module_source, module_package_root, output_path: destination)
      readme = ERB.new(template_root.join("README.md.erb").read, trim_mode: "-").result(binding)
      scenario_json = ERB.new(template_root.join("scenario.json.erb").read, trim_mode: "-").result(binding)

      output_path.join("main.tf").write(main_tf)
      output_path.join("variables.tf").write(template_root.join("variables.tf").read)
      output_path.join("outputs.tf").write(template_root.join("outputs.tf").read)
      output_path.join("README.md").write(readme)
      output_path.join("scenario.json").write(scenario_json)
      output_path.join("tofu.tfvars.example").write(template_root.join("tofu.tfvars.example").read)
    end

    def generate_bastion_handoff(output_path, manifest)
      config = manifest.kubernetes_component_values(layer: "infrastructure", component: "bastion")
      user = config.fetch("user", "bastion")
      key_descriptions = (Array(config["digitalocean_keys"]) + Array(config["authorized_keys"])).filter_map do |key|
        description = key.is_a?(Hash) ? key["description"] : nil
        description.is_a?(String) && !description.strip.empty? ? "- #{description}" : nil
      end
      key_summary = key_descriptions.empty? ? "- No additional key descriptions were provided." : key_descriptions.join("\n")
      output_path.join("bastion-access.md").write(<<~MARKDOWN)
        # Bastion access

        The bastion is provisioned with a Reserved IP and the non-root SSH user
        `#{user}`. The bastion does not receive a kubeconfig or Kubernetes
        credentials.

        Configured SSH keys:

        #{key_summary}

        Retrieve the address from the generated stack:

        ```sh
        BASTION_IP="$(tofu output -raw bastion_ip_address)"
        CLUSTER_HOST="$(tofu output -raw cluster_endpoint | sed -E 's#^https?://##; s#/$##')"
        ```

        ## Third-party SSH access

        To grant a third party access, add their **public** key to
        `spec.layers.infrastructure.components.bastion.values.authorized_keys`
        in the OPSd manifest and set a description that identifies its owner.
        Public keys can be reviewed and stored with the configuration. The
        third party keeps their private key on their own workstation; never
        send it to the operator or store it in the manifest, repository, or
        bastion.

        The key is installed for the configured bastion SSH user. It does not
        create a separate Linux account. Add the third party's source IP range
        to `ssh_allow_cidrs` as well, or the SSH firewall will reject the
        connection. They can connect with their own private key:

        ```sh
        ssh -i ~/.ssh/third_party_ed25519 #{user}@${BASTION_IP}
        ```

        For Kubernetes API access, keep kubeconfig on the workstation and use
        the local tunnel described below. To revoke access, remove the public
        key from the manifest and apply the updated configuration. This blocks
        new logins with that key; terminate any existing SSH session separately.

        Use a local tunnel when the Kubernetes API must be reached through the
        bastion:

        ```sh
        ssh -N -L 6443:${CLUSTER_HOST}:443 #{user}@${BASTION_IP}
        ```

        Keep the kubeconfig on the operator workstation, configure its API
        server as `https://127.0.0.1:6443`, and set `tls-server-name` to
        `${CLUSTER_HOST}` for the duration of the tunnel.

        ## Database tunnels

        Forward private database endpoints through the bastion. Replace the
        placeholders with the private endpoint and credentials for the target
        service:

        ```sh
        # PostgreSQL
        ssh -N -L 15432:PRIVATE_POSTGRES_HOST:5432 #{user}@${BASTION_IP}
        psql "postgresql://DB_USER@127.0.0.1:15432/DB_NAME"

        # MySQL
        ssh -N -L 13306:PRIVATE_MYSQL_HOST:3306 #{user}@${BASTION_IP}
        mysql --host=127.0.0.1 --port=13306 --user=DB_USER DB_NAME
        ```

        The private database hostname must resolve from the bastion's VPC.
        Database credentials are not stored on the bastion.

        ## Reusable SSH configuration

        Add a bastion alias to `~/.ssh/config`:

        ```sshconfig
        Host opsd-bastion
            HostName <BASTION_IP>
            User #{user}
            IdentityFile ~/.ssh/platform_ed25519
            IdentitiesOnly yes
            ExitOnForwardFailure yes
            ServerAliveInterval 60
        ```

        Then invoke the tunnels using the alias:

        ```sh
        ssh -N -L 6443:CLUSTER_API_HOST:443 opsd-bastion
        ssh -N -L 15432:PRIVATE_POSTGRES_HOST:5432 opsd-bastion
        ```

        The SSH firewall must allow the operator's source CIDR, and the DOKS
        control-plane firewall must allow the bastion's outbound public IPv4.
        The rendered firewall allows both the Droplet primary IPv4 and its
        Reserved IP.

        For other SSH-reachable private hosts, add a `ProxyJump` host:

        ```sshconfig
        Host private-host
            HostName <PRIVATE_HOST>
            User <REMOTE_USER>
            ProxyJump opsd-bastion
        ```

        Then connect with `ssh private-host`. The private host's SSH key stays
        on the workstation; the bastion does not receive it.
      MARKDOWN
    end

    def externalize_module_sources(main_tf, module_source, module_package_root, output_path:)
      return main_tf if module_source.nil?

      repo = normalize_repo_url(module_source[:repo] || module_source["repo"])
      version = module_source[:version] || module_source["version"]
      return main_tf if repo.nil? || repo.to_s.empty? || version.nil? || version.to_s.empty?

      local_root = Regexp.escape(module_package_root.to_s)
      if module_source[:synced] || module_source["synced"]
        relative_root = Pathname(module_package_root).relative_path_from(Pathname(output_path).expand_path).to_s
        return main_tf.gsub(/#{local_root}\/\/(modules\/[^"\s]+)/) { "#{relative_root}/#{$1}" }
      end

      main_tf.gsub(/#{local_root}\/\/(modules\/[^\"\s]+)/) do
        "git::#{repo}//#{$1}?ref=#{version}"
      end
    end

    def normalize_repo_url(repo)
      repo = repo.to_s
      return repo if repo.empty?

      repo.sub(/\Agit@gitlab\.com:/, "https://gitlab.com/")
    end

    def render_kubernetes_tfvars(manifest)
      config = manifest.primary_kubernetes_config
      minimum, maximum = Manifest.doks_node_bounds(config)
      lines = []
      lines << %(cluster_name        = #{hcl_string(manifest.metadata_name)})
      lines << %(region              = #{hcl_string(manifest.region)})
      lines << %(kubernetes_version  = #{hcl_scalar(config.fetch("kubernetes_version", "latest"))})
      lines << %(cluster_tags        = #{hcl_list(default_tags(manifest, "kubernetes-basic"))})
      lines << %(auto_upgrade        = #{config.fetch("auto_upgrade", true)})
      lines << %(surge_upgrade       = #{config.fetch("surge_upgrade", true)})
      lines << %(ha                  = #{config.fetch("ha", false)})
      lines << ""
      lines << %(create_vpc      = #{config.fetch("create_vpc", true)})
      lines << %(vpc_uuid        = #{hcl_scalar(config["vpc_uuid"])})
      lines << %(vpc_name        = #{hcl_string("#{manifest.metadata_name}-vpc")})
      lines << %(vpc_description = #{hcl_string("#{default_project_description(manifest)} VPC")})
      lines << %(vpc_ip_range    = #{hcl_scalar(config["vpc_ip_range"])})
      lines << %(cluster_subnet  = #{hcl_scalar(config["cluster_subnet"])})
      lines << %(service_subnet  = #{hcl_scalar(config["service_subnet"])})
      lines << ""
      lines << %(node_pool_name  = #{hcl_scalar(config.fetch("node_pool_name", "default"))})
      lines << %(node_size       = #{hcl_scalar(config.fetch("node_size", profile_value(manifest.workload_profile)))})
      lines << %(node_count      = #{manifest.doks_node_count})
      lines << %(node_auto_scale = #{config.fetch("node_auto_scale", false)})
      lines << %(node_min_nodes  = #{minimum})
      lines << %(node_max_nodes  = #{maximum})
      lines << %(node_tags       = #{hcl_list(config.fetch("node_tags", manifest.dig("metadata", "tags") || []))})
      lines << %(node_labels     = #{hcl_map(config.fetch("node_labels", manifest.dig("metadata", "labels") || {}))})
      lines << ""
      lines << %(maintenance_day        = #{hcl_scalar(config["maintenance_day"])})
      lines << %(maintenance_start_time = #{hcl_scalar(config["maintenance_start_time"])})
      lines << %(maintenance_duration   = #{hcl_scalar(config["maintenance_duration"])})
      lines << ""
      lines << %(project_name        = #{hcl_string(manifest.metadata_name)})
      lines << %(project_description = #{hcl_string(default_project_description(manifest))})
      lines << %(project_purpose     = "Service or API")
      lines << %(project_environment = #{hcl_string(capitalize(manifest.environment))})
      lines.join("\n") + "\n"
    end

    def hcl_map(hash)
      return "{}" if hash.empty?

      body = hash.map do |key, value|
        %(  #{hcl_string(key)} = #{hcl_string(value)})
      end.join("\n")
      "{\n#{body}\n}"
    end

    # HCL interprets template markers even in quotes and rejects JSON's \b and \f.
    HCL_ESCAPES = { '"' => '\"', "\\" => "\\\\", "\n" => '\n', "\r" => '\r', "\t" => '\t',
                    "$" => "$$", "%" => "%%" }.freeze

    def hcl_string(value)
      escaped = value.to_s.gsub(/["\\\x00-\x1f]|[$%](?=\{)/) do |char|
        HCL_ESCAPES.fetch(char) { format('\u%04x', char.ord) }
      end
      %("#{escaped}")
    end

    def hcl_list(items)
      "[" + items.map { |item| hcl_scalar(item) }.join(", ") + "]"
    end

    def hcl_object(hash, indent: 0)
      outer_indent = " " * indent
      inner_indent = " " * (indent + 2)
      body = hash.map do |key, value|
        %(#{inner_indent}#{key} = #{hcl_value(value, indent: indent + 2)})
      end.join("\n")
      "{\n#{body}\n#{outer_indent}}"
    end

    def hcl_list_of_objects(items)
      return "[]" if items.empty?

      body = items.map { |item| hcl_object(item, indent: 2) }.join(",\n")
      "[\n#{body}\n]"
    end

    def hcl_scalar(value)
      case value
      when nil
        "null"
      when true, false, Integer
        value.to_s
      else
        hcl_string(value)
      end
    end

    def hcl_value(value, indent: 0)
      case value
      when Array
        hcl_list(value)
      when Hash
        hcl_object(value, indent: indent)
      else
        hcl_scalar(value)
      end
    end

    def bastion_ssh_keys_payload(config)
      bastion_keys(config["digitalocean_keys"], "ref")
    end

    def bastion_authorized_keys_payload(config)
      bastion_keys(config["authorized_keys"], "key")
    end

    def bastion_keys(entries, key)
      Array(entries).filter_map do |entry|
        next unless entry.is_a?(Hash) && entry[key].is_a?(String) && !entry[key].strip.empty?

        { key => entry[key], "description" => entry["description"] }
      end
    end

    def bastion_outbound_rules_hcl(config)
      rules = case config.fetch("egress_preset", "web")
      when "dns_only"
        egress_outbound_rules(["53"], protocols: %w[tcp udp])
      when "open"
        egress_outbound_rules(["1-65535"], protocols: %w[tcp udp]) +
          egress_outbound_rules([nil], protocols: ["icmp"])
      else
        egress_outbound_rules(["53"], protocols: %w[tcp udp]) +
          egress_outbound_rules(["80", "443"], protocols: ["tcp"]) +
          egress_outbound_rules(["123"], protocols: ["udp"])
      end
      hcl_list_of_objects(rules)
    end

    def egress_outbound_rules(ports, protocols:)
      ports.flat_map do |port|
        protocols.map do |protocol|
          {
            "protocol" => protocol,
            "port_range" => port,
            "destination_addresses" => ["0.0.0.0/0", "::/0"]
          }.compact
        end
      end
    end

    def capitalize(value)
      return value if value.nil? || value.empty?

      value[0].upcase + value[1..]
    end

    def default_tags(manifest, fallback_scenario)
      tags = manifest.dig("metadata", "tags")
      tags = tags.is_a?(Array) && !tags.empty? ? tags.dup : [manifest.environment, "managed-by-opsd"]
      tags << fallback_scenario unless tags.include?(fallback_scenario)
      tags
    end

    def default_project_description(manifest)
      "OPSd #{manifest.family} environment #{manifest.metadata_name}"
    end

    def profile_value(value)
      value.to_s
    end

    def composer_store
      @composer_store ||= ComposerStore.new(app_root: @app_root)
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end
  end
end
