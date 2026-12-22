# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/kubernetes_layer_renderer"
require "opsd/platform_renderer"
require "opsd/manifest_yaml"
require "opsd/exit_pack_exporter"

class ApplicationChartTest < Minitest::Test
  def example(name)
    OPSd::Manifest.new(OPSd::ManifestYaml.load_file(File.expand_path("../examples/applications/#{name}.yaml", __dir__)))
  end

  def component(manifest)
    manifest.layers.dig("applications", "components", "web-app")
  end

  def apps(manifest)
    component(manifest).dig("values", "workloads")
  end

  def test_examples_are_valid_and_gitops_points_at_the_rendered_layer
    %w[internal catalog frontend shop].each do |name|
      sample = example(name)
      sample.validate!
      assert_includes %w[development staging production], sample.environment, name
    end
    manifest = example("frontend")
    Dir.mktmpdir do |dir|
      root = Pathname(dir)
      OPSd::KubernetesLayerRenderer.new(workspace_root: root).render(root, manifest)
      app = YAML.safe_load_file(root.join("layers/00-bootstrap/argocd/applications/applications.yaml"))
      assert_equal "environments/demo/layers/40-applications", app.dig("spec", "source", "path")
      notes = root.join("layers/40-applications/README.md").read
      assert_includes notes, "workloads.yaml"
      assert_includes notes, "Secret `api-auth` key `token`"
      assert_includes notes, "ConfigMap `api-config` key `region`"
      assert_includes notes, "pull Secret `registry-pull`"
      refute_includes notes, "LOG_LEVEL"
      assert_includes OPSd::ExitPackExporter::OPTIONAL_ARTIFACTS, OPSd::ApplicationChart::OUTPUT
    end
  end

  def test_rejects_bad_images_credentials_ports_and_route_overrides
    [
      { "image" => { "repository" => "example" } },
      { "image" => { "repository" => "registry/user:tag", "tag" => "1" } },
      { "image" => { "repository" => "registry/user", "tag" => "latest" } },
      { "image" => { "repository" => "app", "tag" => "v1", "digest" => "sha256:#{'a' * 64}" } },
      { "containerPort" => 0 }, { "servicePort" => "8080" }, { "replicaCount" => -1 },
      { "imagePullSecrets" => ["a", "a"] }, { "namespace" => "../other" },
      { "env" => { "KEY" => { "secretKeyRef" => { "key" => "x" } } } },
      { "env" => { "KEY" => { "secretKeyRef" => { "name" => "team", "key" => "x", "value" => "sentinel" } } } },
      { "env" => { "KEY" => { "secret" => "sentinel" } } },
      { "gateway" => "public" }, { "route" => { "hostname" => "unmanaged.example.org" } }
    ].each do |change|
      manifest = example("internal")
      apps(manifest)["web"].merge!(change)
      error = assert_raises(OPSd::Manifest::ValidationError) { manifest.validate! }
      assert_includes error.errors.join, "workloads.web"
      refute_includes error.errors.join, "sentinel"
    end
    assert_raises(RuntimeError) { OPSd::ManifestYaml.load("env:\n  X: a\n  X: b\n", "demo.yaml") }
  end

  def test_explicit_gateway_is_required_and_only_assigned_once
    manifest = example("frontend")
    apps(manifest)["api"]["gateway"] = "public"
    error = assert_raises(OPSd::Manifest::ValidationError) { manifest.validate! }
    assert_includes error.errors.join, "already assigned"
    apps(manifest)["api"].delete("gateway")
    manifest.layers.dig("infrastructure", "components", "gateway-api", "values", "public").delete("hostname")
    error = assert_raises(OPSd::Manifest::ValidationError) { manifest.validate! }
    assert_includes error.errors.join, "HTTPS hostname"
  end

  def test_workloads_are_sorted_and_gateway_is_resolved_from_the_profile
    manifest = example("frontend")
    Dir.mktmpdir do |dir|
      root = Pathname(dir)
      chart = fixture_chart(root)
      pin = OPSd::ApplicationChart.pin(root)
      public_releases = OPSd::ApplicationChart.releases(manifest, root, pin)
      assert_equal %w[api frontend], public_releases.map(&:first)
      refute public_releases.first.last.key?("route")
      assert_equal "demo", public_releases.last[1]
      assert_equal({ "gateway" => "opsd-public-gateway", "namespace" => "default",
                     "hostname" => "app.example.com" }, public_releases.last.last["route"])
      profiles = manifest.layers.dig("infrastructure", "components", "gateway-api", "values")
      profiles["private"] = profiles.delete("public")
      apps(manifest)["frontend"]["gateway"] = "private"
      manifest.validate!
      assert_equal "opsd-private-gateway", OPSd::ApplicationChart.releases(manifest, root, pin).last.last.dig("route", "gateway")
      chart.join("values.yaml").write("replicaCount: 7\n")
      assert_raises(RuntimeError) { OPSd::ApplicationChart.releases(manifest, root, pin) }
      assert_raises(RuntimeError) { OPSd::ApplicationChart.releases(manifest, root, nil) }
    end
  end

  def test_render_writes_only_enabled_workloads_and_updates_one_image
    Dir.mktmpdir do |dir|
      root = Pathname(dir)
      modules = root.join("modules/kubernetes")
      fixture_chart(modules)
      lock = { "helm_charts" => [OPSd::ApplicationChart.pin(modules)] }
      # Keep the unit suite independent of Helm. The chart repository tests
      # the real templates, including probes, selectors and invalid values.
      helm = root.join("helm")
      helm.write(<<~'SCRIPT')
        #!/usr/bin/env ruby
        require "json"
        exit 0 if ARGV.first == "lint"
        values = JSON.parse(File.read(ARGV[ARGV.index("--values") + 1]))
        puts "---", "name: #{ARGV[1]}", "tag: #{values.dig('image', 'tag')}"
      SCRIPT
      helm.chmod(0o755)
      renderer = OPSd::PlatformRenderer.new(workspace_root: root, env: { "PATH" => "#{root}:#{ENV.fetch('PATH')}" })
      manifest = example("internal")
      apps(manifest)["api"] = apps(manifest)["web"].merge("image" => { "repository" => "team/api", "tag" => "v1" })
      render = lambda do |dest|
        renderer.render(manifest:, rendered_dir: root.join(dest), module_lock: lock)
        root.join(dest, OPSd::ApplicationChart::OUTPUT)
      end
      before = render.call("before").read
      assert_equal %w[api web], YAML.load_stream(before).map { |doc| doc["name"] }
      apps(manifest)["api"]["image"]["tag"] = "v2"
      assert_equal before.sub("tag: v1", "tag: v2"), render.call("after").read
      apps(manifest)["api"]["image"]["tag"] = "v1"
      assert_equal before, render.call("rollback").read
      component(manifest)["enabled"] = false
      refute render.call("disabled").exist?
    end
  end

  private

  def fixture_chart(root)
    chart = root.join(OPSd::ApplicationChart::PATH)
    chart.mkpath
    chart.join("Chart.yaml").write("name: web-app\nversion: 0.1.0\n")
    chart
  end
end
