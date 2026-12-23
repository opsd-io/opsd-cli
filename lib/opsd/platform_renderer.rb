# frozen_string_literal: true

require "digest"
require "json"
require "fileutils"
require "open3"
require "pathname"
require "tmpdir"
require "yaml"

require_relative "application_chart"
require_relative "kubernetes_module_values"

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
      root = @workspace_root.join("modules", "kubernetes")
      apps = ApplicationChart.releases(manifest, root, chart_pins["web-app"])
      monitoring_charts = {}
      # Resolve every enabled module before running the first Helm command.
      prepare_charts(manifest, chart_pins).each do |module_id, pin, chart_archive, values|
        stdout = render_chart(module_id, helm_namespace(module_id), chart_archive, values)
        output_dir = rendered.join("platform", "helm")
        output_dir.mkpath
        output_dir.join("#{module_id}.yaml").write(stdout)
        monitoring_charts[module_id] = [pin, values] if MONITORING_CHARTS.include?(module_id)
      end
      unless monitoring_charts.empty?
        write_monitoring_gitops(rendered, monitoring_charts) if manifest.gitops_repository
        write_monitoring_notes(rendered, monitoring_charts, gitops: manifest.gitops_repository)
      end
      unless apps.empty?
        output = rendered.join(ApplicationChart::OUTPUT)
        output.dirname.mkpath
        output.write(render_workloads(root, apps))
      end
      true
    end

    def render_workloads(root, releases)
      releases.map do |name, namespace, values|
        render_chart(name, namespace, root.join(ApplicationChart::PATH), values)
      end.join
    end

    private

    def render_chart(module_id, namespace, chart_archive, values)
      Dir.mktmpdir("opsd-helm-values-") do |dir|
        values_path = Pathname(dir).join("values.yaml")
        values_path.write(JSON.pretty_generate(values))
        args = [chart_archive.to_s, "--values", values_path.to_s, "--namespace", namespace]
        run!("helm", "lint", *args)
        stdout, stderr, status = Open3.capture3(@env, "helm", "template", module_id, *args, "--include-crds")
        raise command_error("helm template #{module_id}", stdout, stderr) unless status.success?

        stdout
      end
    end

    def prepare_charts(manifest, chart_pins)
      modules_root = @workspace_root.join("modules", "kubernetes")
      enabled_chart_ids(manifest).map do |module_id|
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
        chart_archive = @workspace_root.join(".opsd", "cache", "helm", "#{pin.fetch('digest').delete_prefix('sha256:')}.tgz")
        verify_chart!(pin, chart_archive)

        values = KubernetesModuleValues.new(metadata, root: modules_root).resolve(manifest)
        validate_grafana_access!(values) if module_id == "kube-prometheus-stack"
        [module_id, pin, chart_archive, values]
      end
    end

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

    def write_monitoring_notes(rendered, charts, gitops:)
      directory = rendered.join("layers", "20-monitoring")
      directory.mkpath
      notes = ["# Monitoring", "", "Status: enabled.", "", "Review these files before deployment.", ""]
      charts.each do |id, (_, values)|
        notes << "- Helm output: `platform/helm/#{id}.yaml`"
        notes << "- Argo CD Application: `layers/20-monitoring/#{id}.yaml`" if gitops
        next unless id == "kube-prometheus-stack"

        admin = values.dig("grafana", "admin") || {}
        secret = admin["existingSecret"]
        next if secret.to_s.empty?

        notes << "- Prepare Secret `#{MONITORING_NAMESPACE}/#{secret}` with keys " \
                 "`#{admin.fetch('userKey', 'admin-user')}` and `#{admin.fetch('passwordKey', 'admin-password')}`."
      end
      directory.join("README.md").write(notes.join("\n") + "\n")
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
