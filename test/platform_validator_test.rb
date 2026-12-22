# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "pathname"
require "stringio"
require "tmpdir"
require "opsd/platform_validator"

class PlatformValidatorTest < Minitest::Test
  def test_extracts_local_schemas_from_rendered_crds
    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      rendered = workspace.join("rendered")
      rendered.join("platform", "helm").mkpath
      rendered.join("platform", "helm", "argocd.yaml").write(<<~YAML)
        apiVersion: apiextensions.k8s.io/v1
        kind: CustomResourceDefinition
        metadata:
          name: applications.argoproj.io
        spec:
          group: argoproj.io
          names:
            kind: Application
          versions:
            - name: v1alpha1
              served: true
              schema:
                openAPIV3Schema:
                  type: object
                  properties:
                    spec:
                      type: object
      YAML

      rendered.join("layers").mkpath
      rendered.join("layers", "root.yaml").write("apiVersion: argoproj.io/v1alpha1\nkind: Application\nmetadata:\n  name: root\n")
      output = StringIO.new
      check = validator(workspace, {}, output)
      check.send(:generate_custom_resource_schemas, rendered)
      check.stub(:run!, ->(*) {}) do
        check.send(:validate_kubernetes, rendered, FakeManifest.new, offline: true)
      end
      assert_includes output.string, "applications.argoproj.io"

      schema = JSON.parse(workspace.join(".opsd", "cache", "kubeconform", "crds", "application-argoproj.io-v1alpha1.json").read)
      assert_equal "argoproj.io/v1alpha1", schema.dig("properties", "apiVersion", "enum", 0)
      assert_equal "Application", schema.dig("properties", "kind", "enum", 0)
      assert_equal %w[apiVersion kind metadata], schema.fetch("required")
    end
  end

  def test_gateway_and_http_route_use_bundled_schemas_without_network_or_chart_crds
    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      gateway = workspace.join("layers", "public.yaml")
      gateway.dirname.mkpath
      gateway.write(gateway_yaml)
      workspace.join("layers", "route.yaml").write(http_route_yaml)
      check = validator(workspace)
      commands = []
      URI.stub(:open, ->(*) { flunk "Gateway validation must not fetch a schema" }) do
        check.stub(:run!, ->(*command) { commands << command }) do
          [false, true].each do |offline|
            check.send(:generate_custom_resource_schemas, workspace)
            check.send(:validate_kubernetes, workspace, FakeManifest.new, offline:)
          end
        end
      end

      assert_equal 2, commands.size
      assert_equal commands.first, commands.last
      refute_includes commands.first, "-ignore-missing-schemas"
      assert_includes commands.first, "apiextensions.k8s.io/v1/CustomResourceDefinition"
      %w[Gateway HTTPRoute].each do |kind|
        file = OPSd::PlatformValidator::BUNDLED_SCHEMAS.join("#{kind.downcase}-gateway.networking.k8s.io-v1.json")
        schema = JSON.parse(file.read)
        assert_equal ["gateway.networking.k8s.io/v1"], schema.dig("properties", "apiVersion", "enum")
        assert_equal [kind], schema.dig("properties", "kind", "enum")
      end
    end
  end

  def test_kubeconform_checks_the_gateway_listener_in_both_modes
    skip "Requires kubeconform for the listener validation check" unless system("kubeconform", "-v", out: File::NULL, err: File::NULL)

    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      gateway = workspace.join("layers", "public.yaml")
      gateway.dirname.mkpath
      [false, true].each do |offline|
        output = StringIO.new
        check = validator(workspace, {}, output)
        gateway.write(gateway_yaml)
        check.send(:validate_kubernetes, workspace, FakeManifest.new, offline:)
        assert_includes output.string, "Valid: 1, Invalid: 0, Errors: 0, Skipped: 0"

        gateway.write(gateway_yaml.sub("port: 80", "port: 65536"))
        error = assert_raises(RuntimeError) { check.send(:validate_kubernetes, workspace, FakeManifest.new, offline:) }
        assert_includes error.message, "/spec/listeners/0/port"
      end
    end
  end

  def test_kubeconform_checks_http_route_backend_ports_offline
    skip "Requires kubeconform for the route check" unless system("kubeconform", "-v", out: File::NULL, err: File::NULL)

    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      route = workspace.join("layers", "route.yaml")
      route.dirname.mkpath
      output = StringIO.new
      check = validator(workspace, {}, output)
      route.write(http_route_yaml)
      check.send(:validate_kubernetes, workspace, FakeManifest.new, offline: true)
      assert_includes output.string, "Valid: 1, Invalid: 0, Errors: 0, Skipped: 0"

      route.write(http_route_yaml.sub("port: 80", "port: 65536"))
      error = assert_raises(RuntimeError) { check.send(:validate_kubernetes, workspace, FakeManifest.new, offline: true) }
      assert_includes error.message, "/spec/rules/0/backendRefs/0/port"
    end
  end

  def test_missing_custom_schemas_are_actionable_in_both_modes
    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      file = workspace.join("layers", "unsupported.yaml")
      file.dirname.mkpath
      [false, true].each do |offline|
        file.write(gateway_yaml.sub("/v1", "/v2"))
        error = assert_raises(RuntimeError) { validator(workspace).send(:validate_kubernetes, workspace, FakeManifest.new, offline:) }
        assert_includes error.message, "gateway.networking.k8s.io/v2 Gateway"
        assert_includes error.message, "gateway.networking.k8s.io/v1 Gateway"

        file.write("apiVersion: example.org/v1\nkind: Widget\n")
        error = assert_raises(RuntimeError) { validator(workspace).send(:validate_kubernetes, workspace, FakeManifest.new, offline:) }
        assert_includes error.message, "example.org/v1 Widget"
        assert_includes error.message, "matching served CRD"
      end
    end
  end

  def test_reports_invalid_rendered_kubernetes_resources
    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      rendered = workspace.join("rendered")
      rendered.join("layers", "00-bootstrap").mkpath
      rendered.join("layers", "00-bootstrap", "invalid.yaml").write("apiVersion: v1\nkind: Service\n")
      schema_root = workspace.join(".opsd", "cache", "kubeconform", "builtin", "v1.33.0-standalone-strict")
      schema_root.mkpath
      schema_root.join("service-v1.json").write("{}")
      fake_bin = workspace.join("bin")
      fake_bin.mkpath
      kubeconform = fake_bin.join("kubeconform")
      kubeconform.write("#!/bin/sh\necho 'invalid.yaml: Service invalid' >&2\nexit 1\n")
      kubeconform.chmod(0o755)

      error = assert_raises(RuntimeError) do
        validator(workspace, "PATH" => fake_bin.to_s).send(:validate_kubernetes, rendered, FakeManifest.new, offline: false)
      end

      assert_includes error.message, "invalid.yaml: Service invalid"
    end
  end

  def test_offline_validation_fails_before_running_iac_tools_when_provider_cache_is_missing
    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      rendered = workspace.join("rendered")
      rendered.mkpath

      error = assert_raises(RuntimeError) do
        validator(workspace, {}).send(:validate_iac, rendered, offline: true)
      end

      assert_includes error.message, "terraform and tofu providers"
      assert_includes error.message, "with network access"
    end
  end

  def test_offline_validation_reports_the_missing_kubernetes_schema
    Dir.mktmpdir("opsd-platform-validator-test-") do |root|
      workspace = Pathname(root)
      rendered = workspace.join("rendered")
      manifest_file = rendered.join("layers", "00-bootstrap", "deployment.yaml")
      manifest_file.dirname.mkpath
      manifest_file.write("apiVersion: apps/v1\nkind: Deployment\n")

      error = assert_raises(RuntimeError) do
        validator(workspace, {}).send(:validate_kubernetes, rendered, FakeManifest.new, offline: true)
      end

      assert_includes error.message, "deployment.yaml"
      assert_includes error.message, "apps/v1 Deployment"
    end
  end

  private

  def http_route_yaml
    <<~YAML
      apiVersion: gateway.networking.k8s.io/v1
      kind: HTTPRoute
      metadata:
        name: frontend
      spec:
        parentRefs:
          - name: opsd-public-gateway
            sectionName: https
        rules:
          - backendRefs:
              - name: frontend
                port: 80
    YAML
  end

  def gateway_yaml
    <<~YAML
      apiVersion: gateway.networking.k8s.io/v1
      kind: Gateway
      metadata:
        name: opsd-public-gateway
      spec:
        gatewayClassName: cilium
        listeners:
          - name: http
            protocol: HTTP
            port: 80
    YAML
  end

  def validator(workspace, env = {}, output = StringIO.new)
    OPSd::PlatformValidator.new(workspace_root: workspace, app_root: workspace, env: ENV.to_h.merge(env), stdout: output)
  end

  class FakeManifest
    def primary_kubernetes_config
      { "kubernetes_version" => "1.33.0" }
    end
  end
end
