# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/cli"
require_relative "support/cli_workspace"

class DoksMutationsTest < Minitest::Test
  include CliWorkspace

  # Unmodified provider inputs from opsd-io/modules-digitalocean v0.3.0.
  PIN = "43831065adb68e6a4464da1d7686e5fb89c974ae"
  FIXTURE = File.expand_path("fixtures/modules-digitalocean-v0.3.0", __dir__)
  REVISION = ENV.fetch("GITHUB_SHA") { `git -C #{__dir__.shellescape} rev-parse --short HEAD`.strip }
  SMALL = "db-s-1vcpu-1gb"
  LARGE = "db-s-2vcpu-4gb"
  VM = { "id" => "jump", "type" => "vm", "role" => "bastion", "profile" => "s-1vcpu-1gb" }.freeze
  LB = { "id" => "lb", "visibility" => "public", "protocol" => "http", "port" => 80, "target_port" => 8080 }.freeze
  BUCKET = { "id" => "assets", "profile" => "standard", "visibility" => "private" }.freeze
  CDN = { "id" => "cdn", "origin" => "assets", "visibility" => "public" }.freeze

  def test_catalog_coverage
    workspace do
      rules = @variant.dig("capabilities", "editable")
      expected = {
        "compute_groups" => { "add" => false, "remove" => false, "scale" => true, "min_count" => 1,
                              "max_count" => 1, "allowed_types" => ["cluster"], "allowed_roles" => %w[kubernetes cluster],
                              "allowed_profiles" => ["s-2vcpu-4gb"] },
        "databases" => { "add" => true, "remove" => true, "max_count" => 2, "allowed_engines" => %w[postgres mysql] },
        "caches" => { "add" => true, "remove" => true, "max_count" => 1, "allowed_engines" => ["valkey"] }
      }
      %w[nodes load_balancers object_storage cdn_endpoints].each do |section|
        # Released metadata incorrectly advertised these four operations.
        legacy = { "add" => true, "remove" => true, "max_count" => 5 }
        legacy.merge!("max_count" => 10, "allowed_types" => ["vm"], "allowed_roles" => ["bastion"]) if section == "nodes"
        disabled = { "add" => false, "remove" => false, "max_count" => 0 }
        assert_includes [legacy, disabled], rules[section], context(section)
        expected[section] = rules[section]
      end
      assert_equal expected, rules, context("extend the mutation tests for changed capabilities")
      description = cli("describe blueprint kubernetes-foundation --variant kubernetes")
      assert_includes description, "add postgres database"
      assert_includes description, "add valkey cache"
      refute_match(/load balancer|object storage|CDN endpoint|singleton VM|resize compute size/i, description)
    end
  end

  def test_fixed_pool_scaling_and_rollback
    workspace do
      base = render
      assert_match(/node_count\s+= var\.node_count$/, base[:main])
      assert_match(/^node_count\s+= 1$/, base[:vars])
      scale = "scale compute-group demo.yaml cluster --replicas"
      cli("#{scale} 2")
      two = render
      assert_equal 2, group["replicas"]
      assert_equal base[:vars].sub(/^(node_count\s+= )1$/) { "#{$1}2" }, two[:vars], context("scale to two workers")
      assert_equal base[:main], two[:main]
      cli("#{scale} 2")
      assert_equal two, render
      cli("#{scale} 1")
      assert_equal base, render
      edit { |spec| spec["compute_groups"][0]["config"].delete("node_count") }
      cli("#{scale} 2")
      assert_equal two, render
      cli("#{scale} 1")
      reject("#{scale} 0", "at least 1")
      reject("scale compute-group demo.yaml missing --replicas 2", "not found")
      reject("remove compute-group demo.yaml cluster", "exactly one cluster")
      reject("resize compute-group demo.yaml cluster --profile s-4vcpu-8gb", "profile")
      cli("resize compute-group demo.yaml cluster --profile s-2vcpu-4gb")
      assert_equal base, render
      edit { |spec| spec["compute_groups"][0]["config"]["node_size"] = "s-4vcpu-8gb" }
      assert_match(/^node_size\s+= "s-4vcpu-8gb"$/, render[:vars])
      cli("resize compute-group demo.yaml cluster --profile s-2vcpu-4gb")
      assert_equal base, render
    end
  end

  def test_existing_counts_autoscaling_and_metadata
    workspace do
      base = render
      edit do |spec|
        pool = spec["compute_groups"].first
        pool["replicas"] = 4
        pool["config"].delete("node_count")
      end
      assert_includes cli("validate manifest demo.yaml"), "config.node_count"
      assert_equal base, render
      edit { |spec| spec["compute_groups"][0]["config"]["node_count"] = 2 }
      assert_includes cli("verify config demo.yaml"), "OPSD-DOKS-COUNT"
      assert_match(/^node_count\s+= 2$/, render[:vars])
      edit { |spec| spec["compute_groups"][0]["config"]["node_count"] = 0 }
      reject("validate manifest demo.yaml", "node_count")
      edit do |spec|
        spec["compute_groups"][0]["config"]["node_count"] = 2
        spec["compute_groups"][0].delete("replicas")
      end
      reject("validate manifest demo.yaml", "replicas")
      edit do |spec|
        pool = spec["compute_groups"].first
        pool["replicas"] = 2
        pool["config"].merge!("node_auto_scale" => true, "node_min_nodes" => 2, "node_max_nodes" => 5)
      end
      reject("scale compute-group demo.yaml cluster --replicas 3", "node_min_nodes")
      auto = render
      assert_match(/^node_auto_scale\s+= true$/, auto[:vars])
      assert_match(/^node_min_nodes\s+= 2$/, auto[:vars])
      assert_match(/^node_max_nodes\s+= 5$/, auto[:vars])
      edit { |spec| spec["compute_groups"][0]["metadata"] = { "labels" => { "owner" => "platform" } } }
      assert_equal auto, render
    end
  end

  def test_a_variant_with_scaling_disabled_rejects_direct_pool_edits
    workspace do
      path = "modules/digitalocean/blueprints/kubernetes-foundation.yaml"
      blueprint = YAML.load_file(path)
      blueprint.dig("variants", 0, "capabilities", "editable", "compute_groups")["scale"] = false
      File.write(path, YAML.dump(blueprint))
      render
      reject("scale compute-group demo.yaml cluster --replicas 2", "config.node_count")
      edit { |spec| spec["compute_groups"][0]["config"]["node_count"] = 2 }
      reject_yaml("compute_groups")
    end
  end

  def test_database_and_cache_lifecycle
    workspace do
      base = render
      %w[postgres mysql valkey].each do |engine|
        kind = engine == "valkey" ? "cache" : "database"
        add = "add #{kind} #{engine} demo.yaml --id primary"
        cli(add)
        small = render
        assert_match(/module "#{engine}" \{[^}]*size\s+= "#{SMALL}"/, small[:main], context(add))
        assert_equal base[:vars], small[:vars]
        reject(add, "already exists")
        reject("resize #{kind} demo.yaml absent --profile #{LARGE}", "not found")
        reject("resize #{kind} demo.yaml primary --profile invalid", "profile")
        cli("resize #{kind} demo.yaml primary --profile #{LARGE}")
        assert_equal small[:main].sub(SMALL, LARGE), render[:main], context("resize #{engine}")
        edit { |spec| spec["#{kind}s"].first["lifecycle"] = { "prevent_destroy" => true } }
        reject("remove #{kind} demo.yaml primary", "prevent_destroy")
        edit { |spec| spec["#{kind}s"].first.delete("lifecycle") }
        cli("remove #{kind} demo.yaml primary")
        assert_equal base, render
        reject("remove #{kind} demo.yaml primary", "not found")
      end
      cli("add database postgres demo.yaml --id one")
      cli("add database mysql demo.yaml --id two")
      cli("add cache valkey demo.yaml --id kv")
      reject("add database postgres demo.yaml --id three", "at most")
      reject("add cache valkey demo.yaml --id kv2", "at most")
      mixed = render
      cli("remove database demo.yaml two")
      after = render
      refute_includes after[:main], 'module "mysql"'
      %w[postgres valkey].each do |name|
        pattern = /^module "#{name}" \{.*?^\}/m
        refute_nil mixed[:main][pattern]
        assert_equal mixed[:main][pattern], after[:main][pattern]
      end
    end
  end

  def test_ignored_requests_never_write
    workspace do
      base = render
      reject("add node vm demo.yaml --id jump --role bastion --profile s-1vcpu-1gb", "components.bastion")
      reject("add load-balancer demo.yaml --id lb --visibility public --port 80 --target-port 8080", "gateway-api")
      reject("add object-storage demo.yaml --id assets", "spec.object_storage")
      reject("add cdn-endpoint demo.yaml --origin assets --id cdn", "does not exist")
      reject("attach compute-group demo.yaml cluster --to missing", "not found")
      assert_equal base, render
      { "nodes" => [VM], "load_balancers" => [LB], "object_storage" => [BUCKET] }.each do |section, entries|
        edit { |spec| spec[section] = entries }
        reject_yaml(section)
        case section
        when "load_balancers"
          reject("attach compute-group demo.yaml cluster --to lb", "spec.load_balancers")
          edit { |spec| spec["compute_groups"][0]["attach_to"] = ["lb"] }
          reject("attach compute-group demo.yaml cluster --to lb", "spec.load_balancers")
          reject("detach compute-group demo.yaml cluster --from lb", "spec.load_balancers")
          cli("remove load-balancer demo.yaml lb")
          refute group.key?("attach_to")
        when "nodes"
          cli("remove node demo.yaml jump")
        when "object_storage"
          reject("add cdn-endpoint demo.yaml --origin assets --id cdn", "spec.cdn_endpoints")
          reject("add object-storage demo.yaml --id assets", "already exists")
          cli("remove object-storage demo.yaml assets")
        end
        assert_equal base, render
      end
    end
  end

  def test_invalid_load_balancer_and_storage_fields
    workspace do
      edit { |spec| spec["load_balancers"] = [LB.merge("port" => 0, "visibility" => "wrong")] }
      reject("validate manifest demo.yaml", "port")
      reject("verify config demo.yaml", "visibility")
      edit do |spec|
        spec["load_balancers"] = []
        spec["object_storage"] = [BUCKET.merge("visibility" => "wrong")]
      end
      reject("validate manifest demo.yaml", "visibility")
    end
  end

  def test_legacy_storage_cleanup
    workspace do
      base = render
      edit do |spec|
        spec["object_storage"] = [BUCKET]
        spec["cdn_endpoints"] = [CDN]
        spec["compute_groups"][0]["links"] = ["assets"]
      end
      reject_yaml("cdn_endpoints")
      reject("add cdn-endpoint demo.yaml --origin assets --id cdn", "already exists")
      reject("remove cdn-endpoint demo.yaml cdn", "spec.object_storage")
      edit { |spec| spec["object_storage"][0]["lifecycle"] = { "prevent_destroy" => true } }
      reject("remove object-storage demo.yaml assets", "prevent_destroy")
      edit { |spec| spec["object_storage"][0].delete("lifecycle") }
      cli("remove object-storage demo.yaml assets")
      assert_empty YAML.load_file("demo.yaml").dig("spec", "cdn_endpoints")
      refute group.key?("links")
      assert_equal base, render
    end
  end

  def test_bastion_uses_the_layer
    workspace do
      base = render
      assert_match(/module "bastion" \{\s+count\s+= 0/, base[:main])
      refute base[:handoff]
      edit { |spec| bastion(spec)["enabled"] = true }
      assert_includes cli("verify config demo.yaml"), "OPSD-DOKS-BASTION"
      edit do |spec|
        bastion(spec)["values"].merge!("digitalocean_keys" => [{ "ref" => "team" }],
                                        "ssh_allow_cidrs" => ["198.51.100.0/24"])
      end
      refute_includes cli("verify config demo.yaml"), "OPSD-DOKS-BASTION"
      enabled = render
      assert_match(/module "bastion" \{\s+count\s+= 1/, enabled[:main])
      assert_includes enabled[:main], "198.51.100.0/24"
      assert enabled[:handoff]
      reject("add node vm demo.yaml --id jump --role bastion --profile s-1vcpu-1gb", "components.bastion")
      assert_equal enabled, render
      edit { |spec| bastion(spec)["enabled"] = false }
      disabled = render
      assert_match(/module "bastion" \{\s+count\s+= 0/, disabled[:main])
      refute disabled[:handoff]
      assert_includes disabled[:main], "198.51.100.0/24"
    end
  end

  private

  def workspace
    source = File.expand_path(ENV.fetch("OPSD_TEST_DIGITALOCEAN", FIXTURE))
    Dir.mktmpdir do |dir|
      with_opsd_env(dir) do
        Dir.chdir(dir) do
          provider = "modules/digitalocean"
          FileUtils.mkdir_p("#{provider}/blueprints")
          %w[opsd.yaml blueprints/kubernetes-foundation.yaml].each do |file|
            FileUtils.cp(File.join(source, file), "#{provider}/#{file}")
          end
          blueprint = YAML.load_file("#{provider}/blueprints/kubernetes-foundation.yaml")
          @variant = blueprint["variants"].fetch(0)
          resolution = { repo: "https://github.com/opsd-io/modules-digitalocean.git", version: "v0.3.0", commit: PIN }
          data = OPSd::BlueprintManifest.new.build({ id: blueprint["id"] }, @variant, provider: "digitalocean", resolution:)
          File.write("demo.yaml", YAML.dump(data))
          @renders = 0
          yield
        end
      end
    end
  end

  def context(operation)
    "CLI #{REVISION}, DigitalOcean #{PIN}, #{operation}"
  end

  def cli(command, success: true)
    status = 0
    output = capture_io do
      OPSd::CLI.run(command.split)
    rescue SystemExit => e
      status = e.status
    end.join
    assert_equal success, status.zero?, context("#{command}: #{output}")
    output
  end

  def reject(command, message)
    source = File.binread("demo.yaml")
    lock = File.binread("opsd.lock.yaml") if File.exist?("opsd.lock.yaml")
    assert_includes cli(command, success: false), message, context(command)
    assert_equal source, File.binread("demo.yaml"), context(command)
    assert_equal lock, File.binread("opsd.lock.yaml") if lock
  end

  def reject_yaml(section)
    reject("validate manifest demo.yaml", "spec.#{section}")
    reject("verify config demo.yaml", "spec.#{section}")
    reject("render manifest demo.yaml --output rejected", "spec.#{section}")
    refute File.exist?("rejected")
  end

  def edit
    data = YAML.load_file("demo.yaml")
    yield data["spec"], data
    File.write("demo.yaml", YAML.dump(data))
  end

  def group
    YAML.load_file("demo.yaml").dig("spec", "compute_groups", 0)
  end

  def bastion(spec)
    spec.dig("layers", "infrastructure", "components", "bastion")
  end

  def render
    output = "render-#{@renders += 1}"
    cli("validate manifest demo.yaml")
    cli("render manifest demo.yaml --output #{output}")
    { main: File.read("#{output}/main.tf"), vars: File.read("#{output}/opsd.auto.tfvars"),
      handoff: File.file?("#{output}/bastion-access.md") }
  end
end
