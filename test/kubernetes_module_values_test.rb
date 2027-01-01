# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/kubernetes_module_values"

class KubernetesModuleValuesTest < Minitest::Test
  def setup
    @root = Pathname(Dir.mktmpdir)
    @dir = @root.join("modules/monitoring/loki")
    @dir.mkpath
    @schema = @dir.join("schema.yaml")
    @schema.write("type: object\n")
    @dir.join("defaults.yaml").write("{}\n")
    @metadata = OPSd::KubernetesModule.new({
      "metadata" => { "id" => "loki" },
      "spec" => { "layer" => "monitoring", "defaults" => "defaults.yaml", "schema" => "schema.yaml",
                  "supported_providers" => %w[digitalocean aws], "validation" => { "mode" => "strict" } }
    }, source_path: @dir.join("module.yaml"))
    @component = { "enabled" => true, "values" => {} }
    @manifest = OPSd::Manifest.new({ "spec" => {
      "provider" => "digitalocean",
      "layers" => { "monitoring" => { "enabled" => true, "components" => { "loki" => @component } } }
    } })
  end

  def teardown
    @root.rmtree
  end

  def test_provider_selection_deep_merge_and_final_validation
    @dir.join("defaults.yaml").write("limits: {cpu: 1, memory: 1Gi, disk: 10Gi, retention: 1d}\nlabels: [base]\n")
    extension("digitalocean").write("limits: {memory: 2Gi, disk: 20Gi, retention: 2d}\nlabels: [provider]\n")
    extension("aws").write("limits: {memory: 8Gi}\n")
    @component["values"] = { "limits" => { "disk" => "30Gi", "retention" => "3d" } }
    @component["provider_overrides"] = {
      "digitalocean" => { "values" => { "limits" => { "retention" => "4d" } } },
      "aws" => { "values" => { "labels" => ["aws"] } }
    }
    @schema.write("type: object\nproperties:\n  limits:\n    properties:\n      memory: {enum: [2Gi, 8Gi]}\n")
    assert_equal({ "limits" => { "cpu" => 1, "memory" => "2Gi", "disk" => "30Gi", "retention" => "4d" },
                   "labels" => ["provider"] }, resolve)
    @manifest.spec["provider"] = "aws"
    assert_equal({ "limits" => { "cpu" => 1, "memory" => "8Gi", "disk" => "30Gi", "retention" => "3d" },
                   "labels" => ["aws"] }, resolve)
    @component["provider_overrides"]["aws"]["values"]["limits"] = { "memory" => "invalid" }
    assert_error("values.limits.memory")
  end

  def test_local_references_arrays_conditions_and_dependencies
    @schema.write(<<~YAML)
      type: object
      additionalProperties: false
      $defs:
        host:
          type: string
          minLength: 1
          pattern: "^https://"
      properties:
        route:
          type: object
          properties:
            enabled: {type: boolean}
        hosts:
          type: array
          minItems: 1
          maxItems: 2
          uniqueItems: true
          items: {$ref: "#/$defs/host"}
        secret: {type: string}
        replicas: {type: integer}
      if:
        required: [route]
        properties:
          route:
            required: [enabled]
            properties: {enabled: {const: true}}
      then:
        required: [hosts]
      dependentSchemas:
        hosts:
          required: [secret]
    YAML
    values = @component.fetch("values")
    values["route"] = { "enabled" => false }
    assert_equal values, resolve
    values["route"]["enabled"] = true
    assert_error("values.hosts is required")
    values["hosts"] = []
    assert_error("values.hosts must have at least")
    values["hosts"] = ["https://example.test"]
    assert_error("values.secret is required")
    values["secret"] = "reference"
    assert_equal values, resolve
    values["hosts"] << "invalid"
    assert_error("values.hosts[1] must match")
    values["hosts"][1] = values["hosts"][0]
    assert_error("values.hosts must contain unique")
    values["hosts"] = %w[https://one https://two https://three]
    assert_error("values.hosts must have at most")
    values["hosts"] = [""]
    assert_error("values.hosts[0] must have at least")
    values["replicas"] = "1"
    assert_error("values.replicas")
    values["typo"] = "unused"
    assert_error("values.typo is not supported")
  end

  def test_numeric_constraints_report_the_declared_bound
    @schema.write("properties: {replicas: {type: integer, minimum: 0}, limit: {exclusiveMinimum: 2}}")
    @component["values"] = { "replicas" => 0, "limit" => 3 }
    assert_equal @component["values"], resolve
    @component["values"]["replicas"] = -1
    assert_error("values.replicas must be at least 0")
    @component["values"]["limit"] = 2
    assert_error("values.limit must be greater than 2")
  end

  def test_composed_schema_keeps_nested_diagnostics_in_schema_order
    schema = {
      "type" => "object",
      "allOf" => [{ "required" => ["route"] }],
      "$defs" => { "route_identity" => { "required" => ["host"] } },
      "properties" => {
        "route" => {
          "type" => "object",
          "allOf" => [{ "$ref" => "#/$defs/route_identity" }],
          "if" => { "required" => ["enabled"], "properties" => { "enabled" => { "const" => true } } },
          "then" => { "required" => ["url"] },
          "else" => { "required" => ["disabled_reason"] }
        }
      },
      "additionalProperties" => false
    }
    structure = OPSd::Manifest::Structure.new(schema: schema)

    assert_empty structure.errors({ "route" => { "enabled" => true, "host" => "api.example.com", "url" => "/health" } }, path: "values")
    errors = structure.errors({ "route" => { "enabled" => false }, "unexpected" => true }, path: "values")

    assert_equal [
      "values.route.host is required",
      "values.route.disabled_reason is required",
      "values.unexpected is not supported"
    ], errors
  end

  def test_missing_or_unusable_schema_fails_closed_for_strict_modules
    @schema.unlink
    assert_error("schema.yaml")
    @schema.write("type: object\nunknownAssertion: true\n")
    assert_error("unknownAssertion")
    @schema.write('$ref: https://example.test/schema')
    assert_error("reference")
    @schema.write(<<~YAML)
      $ref: "#/$defs/loop"
      $defs:
        loop: {$ref: "#/$defs/loop"}
    YAML
    assert_error("circular")
    @schema.write("[]")
    assert_error("mapping")
    @metadata.data.fetch("spec")["validation"]["mode"] = "permissive"
    @metadata.data.fetch("spec")["ownership"] = { "type" => "custom" }
    @component["values"]["extra"] = true
    assert_equal({ "extra" => true }, resolve)
  end

  def test_invalid_provider_file_cannot_leak_into_other_providers
    extension("aws").write("[]")
    assert_equal({}, resolve)
    extension("digitalocean").write("[]")
    assert_error("mapping")
    extension("digitalocean").unlink
    extension("digitalocean").make_symlink(Pathname(__FILE__).realpath)
    assert_error("outside the module repository")
  end

  private

  def extension(provider)
    path = @root.join("extensions", provider, "loki", "values.yaml")
    path.dirname.mkpath
    path
  end

  def resolve
    OPSd::KubernetesModuleValues.new(@metadata, root: @root).resolve(@manifest)
  end

  def assert_error(fragment)
    error = assert_raises(RuntimeError) { resolve }
    assert_includes error.message, "Kubernetes module loki"
    assert_includes error.message, fragment
  end
end
