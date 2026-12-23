# frozen_string_literal: true

require "digest"
require "fileutils"
require "minitest/autorun"
require "open3"
require "pathname"
require "tmpdir"
require "yaml"

require "opsd/platform_renderer"

class PlatformRendererTest < Minitest::Test
  def test_renders_enabled_chart_from_locked_archive_with_manifest_values
    Dir.mktmpdir("opsd-platform-renderer-test-") do |root|
      workspace = Pathname(root)
      module_dir = workspace.join("modules", "kubernetes", "modules", "infrastructure", "external-dns")
      module_dir.mkpath
      chart_archive = workspace.join(".opsd", "cache", "helm", "#{Digest::SHA256.hexdigest('chart')}.tgz")
      chart_archive.dirname.mkpath
      chart_archive.write("chart")
      File.write(module_dir.join("module.yaml"), module_metadata(chart_archive))
      File.write(module_dir.join("defaults.yaml"), "provider:\n  webhook:\n    env: []\n")
      File.write(module_dir.join("schema.yaml"), "type: object\n")

      extension = workspace.join("modules/kubernetes/extensions/digitalocean/external-dns/values.yaml")
      extension.dirname.mkpath
      extension.write("policy: create-only\n")

      fake_bin = workspace.join("bin")
      fake_bin.mkpath
      helm = fake_bin.join("helm")
      helm.write(<<~'RUBY')
        #!/usr/bin/env ruby
        require "yaml"
        if ARGV.first == "template"
          values_path = ARGV[ARGV.index("--values") + 1]
          values = YAML.safe_load(File.read(values_path))
          puts "apiVersion: v1"
          puts "kind: ConfigMap"
          puts "metadata:\n  name: rendered"
          puts "data:\n  owner: #{values.fetch('txtOwnerId')}\n  policy: #{values.fetch('policy')}"
        end
      RUBY
      helm.chmod(0o755)
      env = ENV.to_h.merge("PATH" => "#{fake_bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH')}")
      rendered = workspace.join("rendered")
      lock = {
        "helm_charts" => [{ "module" => "external-dns", "digest" => "sha256:#{Digest::SHA256.hexdigest('chart')}" }]
      }

      OPSd::PlatformRenderer.new(workspace_root: workspace, env:, stdout: StringIO.new).render(
        manifest: FakeManifest.new,
        rendered_dir: rendered,
        module_lock: lock
      )

      output = rendered.join("platform", "helm", "external-dns.yaml").read
      assert_includes output, "owner: ci-owner"
      assert_includes output, "policy: create-only"
    end
  end

  def test_monitoring_uses_locked_charts_and_matching_values_for_helm_and_gitops
    Dir.mktmpdir("opsd-monitoring-renderer-test-") do |root|
      workspace = Pathname(root)
      digest = Digest::SHA256.hexdigest("chart")
      chart_archive = workspace.join(".opsd", "cache", "helm", "#{digest}.tgz")
      chart_archive.dirname.mkpath
      chart_archive.write("chart")
      modules = { "argocd" => "bootstrap", "loki" => "monitoring", "alloy" => "monitoring" }
      modules.each do |id, layer|
        module_dir = workspace.join("modules", "kubernetes", "modules", layer, id)
        module_dir.mkpath
        module_dir.join("module.yaml").write(module_metadata(chart_archive, id:, layer:))
        module_dir.join("defaults.yaml").write("example:\n  value: default\n")
        module_dir.join("schema.yaml").write("type: object\n")
      end

      extension = workspace.join("modules/kubernetes/extensions/digitalocean/alloy/values.yaml")
      extension.dirname.mkpath
      extension.write("example:\n  value: extension\n")

      bin = workspace.join("bin")
      bin.mkpath
      helm = bin.join("helm")
      helm.write(<<~'RUBY')
        #!/usr/bin/env ruby
        require "yaml"
        if ARGV.first == "template"
          values = YAML.load_file(ARGV[ARGV.index("--values") + 1])
          namespace = ARGV[ARGV.index("--namespace") + 1]
          puts YAML.dump({ "namespace" => namespace, "value" => values.dig("example", "value") })
        end
      RUBY
      helm.chmod(0o755)
      env = ENV.to_h.merge("PATH" => "#{bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH')}")

      data = YAML.load_file(File.expand_path("../examples/kubernetes-environment.yaml", __dir__))
      data.dig("spec", "layers")["monitoring"] = {
        "enabled" => true,
        "components" => {
          "loki" => {
            "enabled" => true,
            "values" => { "example" => { "value" => "manifest" } },
            "provider_overrides" => { "digitalocean" => { "values" => { "example" => { "value" => "provider" } } } }
          },
          "alloy" => { "enabled" => true }
        }
      }
      manifest = OPSd::Manifest.new(data)
      manifest.validate!
      rendered = workspace.join("rendered")
      project_path = rendered.join("layers", "00-bootstrap", "argocd", "projects", "monitoring.yaml")
      project_path.dirname.mkpath
      git_repository = manifest.gitops_repository.fetch("repository_url")
      project_path.write(YAML.dump({ "spec" => { "sourceRepos" => [git_repository] } }))
      pins = modules.keys.map do |id|
        { "module" => id, "chart" => id, "repository" => "https://example.test/charts", "version" => "1.2.3",
          "digest" => "sha256:#{digest}" }
      end
      OPSd::PlatformRenderer.new(workspace_root: workspace, env:, stdout: StringIO.new).render(
        manifest:, rendered_dir: rendered, module_lock: { "helm_charts" => pins }
      )

      assert_equal({ "namespace" => "monitoring", "value" => "provider" },
                   YAML.load_file(rendered.join("platform/helm/loki.yaml")))
      layer = rendered.join("layers", "20-monitoring")
      notes = layer.join("README.md").read
      assert_includes notes, "platform/helm/loki.yaml"
      assert_includes notes, "layers/20-monitoring/alloy.yaml"
      refute_includes notes, "not generated yet"
      loki = YAML.load_file(layer.join("loki.yaml"))
      alloy = YAML.load_file(layer.join("alloy.yaml"))
      assert_equal "loki", loki.dig("metadata", "name")
      assert_equal "1.2.3", loki.dig("spec", "source", "targetRevision")
      assert_equal "provider", loki.dig("spec", "source", "helm", "valuesObject", "example", "value")
      assert_equal "extension", YAML.load_file(rendered.join("platform/helm/alloy.yaml"))["value"]
      assert_equal "extension", alloy.dig("spec", "source", "helm", "valuesObject", "example", "value")
      assert_equal "monitoring", alloy.dig("spec", "destination", "namespace")
      assert_equal "0", loki.dig("metadata", "annotations", "argocd.argoproj.io/sync-wave")
      assert_equal "1", alloy.dig("metadata", "annotations", "argocd.argoproj.io/sync-wave")
      assert_equal [git_repository, "https://example.test/charts"], YAML.load_file(project_path).dig("spec", "sourceRepos")
      refute layer.join("kube-prometheus-stack.yaml").exist?

      # A bad value in the final chart must prevent Helm from touching even the first one.
      schema = workspace.join("modules/kubernetes/modules/monitoring/alloy/schema.yaml")
      schema.write("type: object\nproperties:\n  example:\n    properties:\n      value: {type: boolean}\n")
      invalid = workspace.join("invalid")
      Open3.stub(:capture3, ->(*) { flunk "Helm ran before all charts were validated" }) do
        error = assert_raises(RuntimeError) do
          OPSd::PlatformRenderer.new(workspace_root: workspace, env:).render(
            manifest:, rendered_dir: invalid, module_lock: { "helm_charts" => pins }
          )
        end
        assert_includes error.message, "Kubernetes module alloy: values.example.value must be a boolean"
      end
      refute invalid.exist?
    end
  end

  private

  def module_metadata(chart_archive, id: "external-dns", layer: "infrastructure")
    <<~YAML
      apiVersion: opsd.io/modules/v1alpha1
      kind: KubernetesModule
      metadata:
        id: #{id}
        name: #{id}
        description: Helm module fixture
      spec:
        layer: #{layer}
        source:
          type: helm
          repository: https://example.test/charts
          chart: #{id}
          version: 1.2.3
          digest: sha256:#{Digest::SHA256.file(chart_archive).hexdigest}
        defaults: defaults.yaml
        schema: schema.yaml
        ownership:
          type: official
          repository: opsd-io/modules-kubernetes
        supported_providers: [digitalocean]
        validation:
          mode: strict
    YAML
  end

  class FakeManifest
    def provider
      "digitalocean"
    end

    def gitops_repository
      nil
    end

    def kubernetes_component_enabled?(layer:, component:)
      layer == "infrastructure" && component == "external-dns"
    end

    def kubernetes_external_secrets_enabled?
      false
    end

    def kubernetes_gateway_profile_enabled?(profile:)
      false
    end

    def kubernetes_gateway_values
      { "public" => {}, "private" => {} }
    end

    def kubernetes_external_dns_values
      { "domain_filters" => ["example.test"], "txt_owner_id" => "ci-owner" }
    end
  end
end
