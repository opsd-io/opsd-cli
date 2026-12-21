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

  def test_profile_region_only_defaults_new_manifests
    preview_workspace do
      config = {
        "current_profile" => "east",
        "profiles" => {
          "east" => { "provider" => "digitalocean", "region" => "nyc1" },
          "west" => { "provider" => "digitalocean", "region" => "sfo3" },
          "legacy" => { "provider" => "digitalocean" }
        }
      }
      File.write(".opsd/config", YAML.dump(config))
      init = "init blueprint kubernetes-foundation"
      cli("#{init} east.yaml --variant kubernetes")
      assert_equal "nyc1", YAML.safe_load_file("east.yaml").dig("metadata", "region")
      ENV["OPSD_PROFILE"] = "west"
      cli("#{init} west.yaml --variant kubernetes")
      assert_equal "sfo3", YAML.safe_load_file("west.yaml").dig("metadata", "region")

      # An override must not move existing infrastructure on the next render.
      original = File.binread("east.yaml")
      cli("render manifest east.yaml --output east")
      assert_match(/^region\s+= "nyc1"$/, File.read("east/opsd.auto.tfvars"))
      assert_equal original, File.binread("east.yaml")
      ENV.delete("OPSD_PROFILE")
      cli("render manifest west.yaml --output west")
      assert_match(/^region\s+= "sfo3"$/, File.read("west/opsd.auto.tfvars"))
      cli("config profile use legacy")
      cli("#{init} fallback.yaml --variant kubernetes")
      assert_equal "fra1", YAML.safe_load_file("fallback.yaml").dig("metadata", "region")
    end
  end

  def test_digitalocean_regions_are_validated_offline
    previous = ENV.delete("OPSD_DIGITALOCEAN_EXTRA_REGIONS")
    workspace do
      edit { |_spec, data| data["metadata"]["region"] = "fra1" }
      cli("verify config demo.yaml")
      assert_match(/^region\s+= "fra1"$/, render[:vars])

      %w[whoops far1 xyz1].each do |region|
        edit { |_spec, data| data["metadata"]["region"] = region }
        reject("validate manifest demo.yaml", "metadata.region")
        reject("verify config demo.yaml", "metadata.region")
        reject("render manifest demo.yaml --output rejected", "metadata.region")
        refute File.exist?("rejected")
      end

      ENV["OPSD_DIGITALOCEAN_EXTRA_REGIONS"] = "abc2, xyz1"
      cli("verify config demo.yaml")
      assert_match(/^region\s+= "xyz1"$/, render[:vars])
    end
  ensure
    ENV["OPSD_DIGITALOCEAN_EXTRA_REGIONS"] = previous
  end

  def test_profile_and_environment_tokens_stay_out_of_manifest_render_and_exit_pack
    previous = ENV["TF_VAR_digitalocean_token"]
    ENV["TF_VAR_digitalocean_token"] = "synthetic-env-marker"
    preview_workspace do
      create_local_profile
      data = YAML.safe_load_file(".opsd/config")
      data["profiles"]["work"]["token"] = "synthetic-profile-marker"
      File.write(".opsd/config", YAML.dump(data))
      init = cli("init blueprint kubernetes-foundation demo.yaml --variant kubernetes --wizard")
      render = cli("render manifest demo.yaml --output live")
      assert_includes render, "TF_VAR_digitalocean_token"
      assert_includes render, "live/README.md"
      guide = File.read("live/README.md")
      assert_includes guide, OPSd::DeploymentHelp::DIGITALOCEAN_PLAN
      assert_includes guide, "GitLab CI"
      step = YAML.safe_load(guide[/```yaml\n(.*?)^```/m, 1]).first
      assert_equal '${{ secrets.DIGITALOCEAN_TOKEN }}', step.dig("env", "TF_VAR_digitalocean_token")
      assert_includes step.fetch("run"), "tofu plan -input=false"
      export = cli("export exit-pack live --output handoff.tar.gz")
      forbidden = /synthetic-(profile|env)-marker/
      refute_match forbidden, init + render + export
      refute_match forbidden, File.read("demo.yaml")
      Dir.glob("live/**/*", File::FNM_DOTMATCH).select { |path| File.file?(path) }.each do |file|
        refute_match forbidden, File.binread(file), file
      end
      %w[opsd.auto.tfvars tofu.tfvars.example].each do |file|
        refute_match(/^\s*digitalocean_token\s*=/, File.read("live/#{file}"))
      end
      Zlib::GzipReader.open("handoff.tar.gz") do |gz|
        Gem::Package::TarReader.new(gz).each do |entry|
          refute_match forbidden, entry.read, entry.full_name if entry.file?
        end
      end
    end
  ensure
    ENV["TF_VAR_digitalocean_token"] = previous
  end

  def test_local_quickstart_from_an_empty_profile_to_a_two_worker_exit_pack
    preview_workspace do
      create_local_profile
      cli("init blueprint kubernetes-foundation demo.yaml --variant kubernetes")
      original = File.binread("demo.yaml")
      assert_equal "cluster", group.fetch("id")
      cli("validate manifest demo.yaml")
      output = cli("render manifest demo.yaml --output local/live")
      assert_includes output, "No cloud resources were provisioned"
      assert_includes output, "You can stop here"
      assert_includes output, "billable"
      refute_match(/tofu (init|plan|apply)|opsd bootstrap/, output)
      %w[main.tf opsd.auto.tfvars opsd.lock.yaml].each do |file|
        assert_includes output, "local/live/#{file}"
        assert File.file?("local/live/#{file}")
      end

      FileUtils.cp("demo.yaml", "two-nodes.yaml")
      cli("scale compute-group two-nodes.yaml cluster --replicas 2")
      assert_equal original, File.binread("demo.yaml")
      scaled = YAML.safe_load_file("two-nodes.yaml").dig("spec", "compute_groups", 0)
      assert_equal [2, 2], [scaled["replicas"], scaled.dig("config", "node_count")]
      refute_match(/Warning:/, cli("validate manifest two-nodes.yaml"))
      refute_match(/Warning:/, cli("render manifest two-nodes.yaml --output two-nodes"))
      check_worker_handoff
    end
  end

  def test_rejects_multiple_quickstart_documents_before_any_operation
    preview_workspace do
      create_local_profile
      cli("init blueprint kubernetes-foundation demo.yaml --variant kubernetes")
      FileUtils.cp("demo.yaml", "two-nodes.yaml")
      cli("scale compute-group two-nodes.yaml cluster --replicas 2")
      first = File.binread("demo.yaml")
      File.binwrite("demo.yaml", first + File.binread("two-nodes.yaml"))
      assert_ambiguous_manifest_rejected("second document at line #{first.lines.count + 1}")
    end
  end

  def test_rejects_duplicate_keys_in_nested_mappings
    workspace do
      original = File.read("demo.yaml")
      duplicate = original.sub(/^( +)node_count: 1$/) { |line| "#{line}\n#{$1}\"node_count\": 2" }
      refute_equal original, duplicate
      File.write("demo.yaml", duplicate)
      assert_ambiguous_manifest_rejected("duplicate key at line")
    end
  end

  def test_rejects_ambiguous_input_in_diff_and_export
    preview_workspace do
      create_local_profile
      cli("init blueprint kubernetes-foundation demo.yaml --variant kubernetes")
      cli("render manifest demo.yaml --output live")
      cli("diff live --manifest demo.yaml")
      File.open("demo.yaml", "a") { |f| f.puts "---", "other: document" }
      reject("diff live --manifest demo.yaml", "second document")
      File.open("live/opsd.manifest.yaml", "a") { |f| f.puts "extra: {a: 1, a: 2}" }
      reject("export exit-pack live --output rejected.tar.gz", "duplicate key")
      refute File.exist?("rejected.tar.gz")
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
      assert_includes cli("render manifest demo.yaml --output mismatch"), "Warning: DOKS uses config.node_count"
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

  def test_autoscaling_compares_effective_limits_before_writing
    workspace do
      edit do |spec|
        config = spec["compute_groups"].first["config"]
        config.merge!("node_auto_scale" => true, "node_min_nodes" => 5, "node_max_nodes" => 1)
      end
      reject_yaml("compute_groups[0].config.node_min_nodes")
      edit { |spec| spec["compute_groups"].first["config"].delete("node_max_nodes") }
      reject_yaml("compute_groups[0].config.node_max_nodes")
      refute File.exist?("opsd.lock.yaml")

      edit { |spec| spec["compute_groups"].first["config"]["node_min_nodes"] = 3 }
      cli("verify config demo.yaml")
      equal = render
      assert_match(/^node_min_nodes\s+= 3$/, equal[:vars])
      assert_match(/^node_max_nodes\s+= 3$/, equal[:vars])
      reject("scale compute-group demo.yaml cluster --replicas 4", "node_min_nodes")
      edit { |spec| spec["compute_groups"].first["config"].delete("node_min_nodes") }
      assert_match(/^node_min_nodes\s+= 1$/, render[:vars])
      edit { |spec| spec["compute_groups"].first["config"]["node_min_nodes"] = "five" }
      reject_yaml("compute_groups[0].config.node_min_nodes")
    end
  end

  def test_reusing_a_vpc_requires_a_uuid_before_render
    workspace do
      edit { |spec| spec["compute_groups"].first["config"]["create_vpc"] = false }
      reject_yaml("compute_groups[0].config.vpc_uuid")
      [nil, "", "   ", "vpc-uuid", 42].each do |value|
        edit { |spec| spec["compute_groups"].first["config"]["vpc_uuid"] = value }
        reject_yaml("compute_groups[0].config.vpc_uuid")
      end
      refute File.exist?("opsd.lock.yaml")

      uuid = "e26a6c58-314c-4a56-b575-8b2f48dcc85f"
      edit { |spec| spec["compute_groups"].first["config"]["vpc_uuid"] = uuid }
      cli("verify config demo.yaml")
      existing = render
      assert_match(/^create_vpc\s+= false$/, existing[:vars])
      assert_match(/^vpc_uuid\s+= "#{uuid}"$/, existing[:vars])
      edit do |spec|
        config = spec["compute_groups"].first["config"]
        config.delete("create_vpc")
        config.delete("vpc_uuid")
      end
      managed = render
      assert_match(/^create_vpc\s+= true$/, managed[:vars])
      assert_match(/^vpc_uuid\s+= null$/, managed[:vars])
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

  def test_invalid_doks_names_leave_the_previous_render_and_lock_intact
    workspace do
      render
      snapshot = lambda do
        files = Dir.glob("render-1/**/*", File::FNM_DOTMATCH).select { |path| File.file?(path) }
        files.to_h { |path| [path, File.binread(path)] }
      end
      before = snapshot.call
      assert File.file?("opsd.lock.yaml")
      edit { |_spec, data| data["metadata"]["name"] = 'Acme "Production"' }
      reject("validate manifest demo.yaml", "metadata.name")
      reject("verify config demo.yaml", "metadata.name")
      reject("render manifest demo.yaml --output render-1", "metadata.name")
      reject("render manifest demo.yaml --output invalid", "metadata.name")
      refute File.exist?("invalid")
      assert_equal before, snapshot.call

      edit do |spec, data|
        data["metadata"]["name"] = "acme-1"
        spec["compute_groups"][0]["config"]["node_pool_name"] = "pool\nother"
      end
      reject_yaml("compute_groups[0].config.node_pool_name")
    end
  end

  def test_doks_subnet_validation_with_and_without_gateway
    workspace do
      render
      cluster = "10.240.0.0/16"
      service = "10.241.0.0/19"
      [false, true].each do |gateway|
        edit do |spec|
          spec.dig("layers", "infrastructure", "components")["gateway-api"] = { "enabled" => gateway }
          config = spec.dig("compute_groups", 0, "config")
          config["kubernetes_version"] = gateway ? "1.33.1-do.0" : "latest"
          config.merge!("cluster_subnet" => cluster, "service_subnet" => service)
        end
        cli("verify config demo.yaml")
        assert_includes render[:vars], %("#{cluster}")
        original = File.read("demo.yaml")
        [
          ["cluster_subnet", nil], ["service_subnet", nil], ["cluster_subnet", "invalid"],
          ["service_subnet", "10.241.0.0/33"], ["cluster_subnet", "10.240.1.1/16"],
          ["service_subnet", "10.240.0.0/19"], ["service_subnet", "10.241.0.0/255.255.0.0"],
          ["cluster_subnet", "10.0.0.0/7"], ["service_subnet", "203.0.113.0/24"],
          ["cluster_subnet", "fd00::/64"], ["vpc_ip_range", "10.241.0.0/24"]
        ].each do |key, value|
          edit do |spec|
            config = spec.dig("compute_groups", 0, "config")
            if value
              config[key] = value
            else
              config.delete(key)
            end
          end
          reject_yaml("compute_groups[0].config")
          File.write("demo.yaml", original)
        end
      end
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

  def preview_workspace
    workspace do
      # Keep the published module identity for the export without making a network request.
      catalog = OPSd::ModuleCatalog.new(workspace_root: Dir.pwd)
      pin = { provider: "digitalocean", workspace_root: Pathname.pwd, repo: "https://github.com/opsd-io/modules-digitalocean.git",
              version: "v0.3.0", commit: PIN, resolved_at: "2026-01-01T00:00:00Z" }
      File.delete("demo.yaml", ".opsd/config")
      ENV.delete("OPSD_PROFILE")
      catalog.stub(:resolve, pin) { OPSd::ModuleCatalog.stub(:new, catalog) { yield } }
    end
  end

  def create_local_profile
    previous = $stdin
    $stdin = StringIO.new("\n\n")
    output = cli("config profile create work")
    assert_includes output, "TF_VAR_digitalocean_token"
    refute_includes output, "Create it here"
    cli("config profile use work")
    refute YAML.safe_load_file(".opsd/config").dig("profiles", "work").key?("token")
  ensure
    $stdin = previous
  end

  def check_worker_handoff
    %w[main.tf variables.tf outputs.tf].each do |file|
      assert_equal File.binread("local/live/#{file}"), File.binread("two-nodes/#{file}"), file
    end
    one = File.read("local/live/opsd.auto.tfvars")
    two = File.read("two-nodes/opsd.auto.tfvars")
    assert_match(/^node_count\s+= 1$/, one)
    assert_equal one.sub(/^node_count\s+= 1$/) { |line| line.sub(/1$/, "2") }, two

    cli("export exit-pack two-nodes --output handoff.tar.gz")
    Zlib::GzipReader.open("handoff.tar.gz") do |gz|
      vars = Gem::Package::TarReader.new(gz).find { |entry| entry.full_name == "exit-pack/opsd.auto.tfvars" }
      assert_equal two, vars.read
    end
  end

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

  def assert_ambiguous_manifest_rejected(message)
    [
      "validate manifest demo.yaml",
      "verify config demo.yaml",
      "render manifest demo.yaml --output rejected",
      "scale compute-group demo.yaml cluster --replicas 4",
      "add database postgres demo.yaml --id primary",
      "remove database demo.yaml primary",
      "modules sync demo.yaml"
    ].each { |command| reject(command, message) }
    refute File.exist?("rejected")
    refute File.exist?("opsd.lock.yaml")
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
