# frozen_string_literal: true

require "digest"
require "json"
require "fileutils"
require "open3"
require "pathname"
require "tmpdir"
require "yaml"

require_relative "kubernetes_module"

module OPSd
  class PlatformRenderer
    MONITORING_CHARTS = %w[kube-prometheus-stack loki alloy].freeze
    MONITORING_NAMESPACE = "monitoring"

    def initialize(workspace_root:, env: ENV, stdout: $stdout)
      @workspace_root = Pathname(workspace_root).expand_path
      @env = env
      @stdout = stdout
    end

    def render(manifest:, rendered_dir:, module_lock:)
      rendered = Pathname(rendered_dir)
      chart_pins = Array(module_lock["helm_charts"]).to_h { |chart| [chart.fetch("module"), chart] }
      modules_root = @workspace_root.join("modules", "kubernetes")
      monitoring_charts = {}
      enabled_chart_ids(manifest).each do |module_id|
        pin = chart_pins[module_id]
        unless pin
          raise "No Helm chart pin found for Kubernetes module #{module_id}; run `opsd modules sync --update` with a module revision that includes it."
        end

        module_path = modules_root.glob("modules/**/module.yaml").find do |path|
          YAML.load_file(path).dig("metadata", "id") == module_id
        end
        raise "Synchronized Kubernetes module not found: #{module_id}" unless module_path

        metadata = KubernetesModule.load(module_path)
        metadata.validate!
        module_dir = module_path.dirname
        spec = metadata.data.fetch("spec")
        chart_archive = @workspace_root.join(".opsd", "cache", "helm", "#{pin.fetch('digest').delete_prefix('sha256:')}.tgz")
        verify_chart!(pin, chart_archive)

        values = YAML.load_file(module_dir.join(spec.fetch("defaults"))) || {}
        values = deep_merge(values, component_values(manifest, module_id))
        validate_grafana_access!(values) if module_id == "kube-prometheus-stack"
        values_dir = Pathname(Dir.mktmpdir("opsd-helm-values-"))
        values_path = values_dir.join("values.yaml")
        # JSON values are accepted by Helm, including empty mappings without YAML document markers.
        values_path.write(JSON.pretty_generate(values))
        begin
          run!("helm", "lint", chart_archive.to_s, "--values", values_path.to_s, "--namespace", helm_namespace(module_id))
          stdout, stderr, status = Open3.capture3(@env, "helm", "template", module_id, chart_archive.to_s,
                                                  "--namespace", helm_namespace(module_id), "--values", values_path.to_s, "--include-crds")
          raise command_error("helm template #{module_id}", stdout, stderr) unless status.success?

          output_dir = rendered.join("platform", "helm")
          output_dir.mkpath
          output_dir.join("#{module_id}.yaml").write(stdout)
          monitoring_charts[module_id] = [pin, values] if MONITORING_CHARTS.include?(module_id)
        ensure
          FileUtils.rm_rf(values_dir)
        end
      end
      write_monitoring_gitops(rendered, monitoring_charts) if manifest.gitops_repository && !monitoring_charts.empty?
      true
    end

    private

    def enabled_chart_ids(manifest)
      ids = []
      ids << "argocd" if manifest.gitops_repository
      ids << "external-dns" if manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "external-dns")
      ids << "external-secrets" if manifest.kubernetes_external_secrets_enabled?
      tls_enabled = %w[public private].any? do |profile|
        manifest.kubernetes_gateway_profile_enabled?(profile:) && !manifest.kubernetes_gateway_values.dig(profile, "hostname").to_s.empty?
      end
      ids << "cert-manager" if tls_enabled
      ids.concat(MONITORING_CHARTS.select { |id| manifest.kubernetes_component_enabled?(layer: "monitoring", component: id) })
      ids
    end

    def component_values(manifest, module_id)
      case module_id
      when "external-dns"
        source_values = manifest.kubernetes_external_dns_values
        domains = source_values.fetch("domain_filters")
        {
          "domainFilters" => domains,
          "policy" => source_values.fetch("policy", "upsert-only"),
          "txtOwnerId" => source_values.fetch("txt_owner_id"),
          "provider" => {
            "webhook" => {
              "env" => [
                { "name" => "DO_TOKEN", "valueFrom" => { "secretKeyRef" => { "name" => source_values.fetch("token_secret_name", "digitalocean-dns"), "key" => "access-token" } } },
                { "name" => "DO_DOMAIN_FILTER", "value" => domains.join(",") }
              ]
            }
          }
        }
      else
        layer = MONITORING_CHARTS.include?(module_id) ? "monitoring" : "infrastructure"
        manifest.kubernetes_component_values(layer:, component: module_id)
      end
    end

    def validate_grafana_access!(values)
      grafana = values.fetch("grafana", {})
      unless grafana.dig("service", "type") == "ClusterIP" &&
             grafana.dig("ingress", "enabled") == false &&
             grafana.dig("grafana.ini", "auth.anonymous", "enabled") == false
        raise "Grafana requires a ClusterIP service, disabled Ingress, and disabled anonymous access."
      end

      routes = grafana.fetch("route", {}).select { |_, route| route["enabled"] == true }
      return if routes.empty?

      route = routes["main"]
      hosts = route && Array(route["hostnames"])
      parents = route && Array(route["parentRefs"])
      operator_secret = grafana.dig("admin", "existingSecret")
      root_url = grafana.dig("grafana.ini", "server", "root_url")
      unless routes.size == 1 && route && route.fetch("kind", "HTTPRoute") == "HTTPRoute" &&
             hosts.size == 1 && hosts.first.is_a?(String) && !hosts.first.empty? &&
             parents.size == 1 && parents.first.is_a?(Hash) && parents.first["sectionName"] == "https" &&
             operator_secret.is_a?(String) && !operator_secret.strip.empty? &&
             ["https://#{hosts.first}", "https://#{hosts.first}/"].include?(root_url) &&
             grafana.dig("grafana.ini", "security", "cookie_secure") == true
        raise "Public Grafana requires one HTTPS route, a matching HTTPS root URL, secure cookies, and an existing operator Secret."
      end
    end

    def write_monitoring_gitops(rendered, charts)
      project_path = rendered.join("layers", "00-bootstrap", "argocd", "projects", "monitoring.yaml")
      project = YAML.load_file(project_path)
      repositories = charts.values.map { |pin, _| pin.fetch("repository") }
      project.fetch("spec").fetch("sourceRepos").concat(repositories).uniq!
      project_path.write(YAML.dump(project))

      layer_dir = rendered.join("layers", "20-monitoring")
      layer_dir.mkpath
      charts.each do |module_id, (pin, values)|
        application = monitoring_application(module_id, pin, values)
        layer_dir.join("#{module_id}.yaml").write(YAML.dump(application))
      end
    end

    def monitoring_application(module_id, pin, values)
      sync_options = ["CreateNamespace=true"]
      # Prometheus Operator CRDs exceed the client-side apply annotation size limit.
      sync_options << "ServerSideApply=true" if module_id == "kube-prometheus-stack"
      {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "Application",
        "metadata" => {
          # Keep the application label aligned with the Helm release's selectors.
          "name" => module_id,
          "namespace" => "argocd",
          "annotations" => { "argocd.argoproj.io/sync-wave" => module_id == "alloy" ? "1" : "0" }
        },
        "spec" => {
          "project" => "monitoring",
          "source" => {
            "repoURL" => pin.fetch("repository"),
            "chart" => pin.fetch("chart"),
            "targetRevision" => pin.fetch("version"),
            "helm" => { "releaseName" => module_id, "valuesObject" => values }
          },
          "destination" => { "server" => "https://kubernetes.default.svc", "namespace" => MONITORING_NAMESPACE },
          "syncPolicy" => {
            "automated" => { "prune" => true, "selfHeal" => true },
            "syncOptions" => sync_options
          }
        }
      }
    end

    def verify_chart!(pin, path)
      raise "Cached Helm chart is missing for #{pin.fetch('module')}; run `opsd modules sync` first." unless path.file?

      actual = "sha256:#{Digest::SHA256.file(path).hexdigest}"
      raise "Cached Helm chart digest mismatch for #{pin.fetch('module')}: expected #{pin.fetch('digest')}, got #{actual}." unless actual == pin.fetch("digest")
    end

    def helm_namespace(module_id)
      MONITORING_CHARTS.include?(module_id) ? MONITORING_NAMESPACE : module_id
    end

    def deep_merge(left, right)
      left.merge(right) do |_key, existing, replacement|
        existing.is_a?(Hash) && replacement.is_a?(Hash) ? deep_merge(existing, replacement) : replacement
      end
    end

    def run!(*command, chdir: nil)
      options = {}
      options[:chdir] = chdir.to_s if chdir
      stdout, stderr, status = Open3.capture3(@env, *command, **options)
      raise command_error(command.join(" "), stdout, stderr) unless status.success?

      @stdout.print(stdout) unless stdout.empty?
    end

    def command_error(command, stdout, stderr)
      output = [stderr, stdout].reject(&:empty?).join("\n").strip
      "#{command} failed#{output.empty? ? '' : ": #{output}"}"
    end
  end
end
