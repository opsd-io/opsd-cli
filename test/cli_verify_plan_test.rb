# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require "minitest/autorun"
require "opsd/cli"
require "opsd/config_verifier"
require "opsd/plan_verifier"
require "opsd/template_store"
require "opsd/contract_store"

class CliVerifyPlanTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  CLI = File.join(ROOT, "bin/opsd")

  def setup
    @verifier = OPSd::PlanVerifier.new(contract_store: OPSd::ContractStore.new(app_root: ROOT))
  end

  def test_incomplete_or_malformed_plans_cannot_pass_as_empty_plans
    [nil, {}, { "resource_changes" => {} }, plan.merge("complete" => false), plan.merge("errored" => true)].each do |data|
      assert_invalid_plan(data, "Expected a complete plan with resource_changes")
    end
    assert_empty @verifier.verify(plan)
  end

  def test_optional_plan_flags_are_json_booleans
    %w[complete errored].each do |flag|
      ["false", "true", 0, 1, nil, [], {}].each do |value|
        assert_invalid_plan(plan.merge(flag => value), "Expected #{flag} to be a JSON boolean (true or false)")
      end
      out, = verify_plan(plan.merge(flag => "false"), status: 1)
      assert_includes out, "[OPSD-PLAN-INVALID] Expected #{flag} to be a JSON boolean"
      refute_includes out, "Plan is supported"
    end
    assert_empty @verifier.verify(plan.merge("errored" => false))
    assert_empty @verifier.verify(plan.merge("complete" => true, "errored" => false))
  end

  def test_output_only_plans_explain_why_verification_stops
    # Saved plans from output "example" { value = "review" }, exported
    # with show -json by the engines in .tool-versions. Timestamps omitted.
    %w[terraform tofu].each do |engine|
      data = JSON.parse(File.read(File.join(ROOT, "test/fixtures/plans/#{engine}-output-only.json")))
      refute data.key?("resource_changes")
      out, = verify_plan(data, status: 1)
      assert_includes out, "[OPSD-PLAN-INVALID] Cannot verify output-only plans"
      assert_includes out, "resource_changes"
      refute_includes out, "Plan is supported"
      assert @verifier.verify(data.merge("resource_changes" => [])).first.blocking?
      assert_empty @verifier.verify(data.merge("resource_changes" => [change(["create"])]))
    end
  end

  def test_malformed_change_identifies_its_index_even_after_valid_changes
    valid = change(["create"])
    [nil, valid.merge("address" => ""), valid.merge("address" => 1), valid.merge("change" => nil),
     valid.merge("change" => {}), change("create"), change([])].each do |invalid|
      assert_invalid_plan(plan(valid, invalid), "Invalid resource_changes[1]")
    end
  end

  def test_additive_plan_passes_without_warnings
    out, err = verify_plan(plan(change(["create"], after: { "name" => "primary" })), status: 0)
    assert_empty err
    assert_includes out, "Plan is supported: plan.json"
    assert_includes out, "Additive changes: 1"
    assert_includes out, "Destructive changes: 0"
    refute_includes out, "Warnings:"
    refute_includes out, "Blocking findings:"
  end

  def test_supported_changes_report_only_capacity_warnings_and_exit_successfully
    data = plan(
      change(["create"], name: "new"),
      change(["read"], name: "lookup"),
      change(["no-op"], name: "unchanged"),
      change(["update"], name: "rename", before: { "name" => "old" }, after: { "name" => "new" }),
      change(["update"], name: "primary", before: { "size" => "small" }, after: { "size" => "large" }),
      change(["update"], name: "worker", before: { "droplet_size" => "small" }, after: { "droplet_size" => "large" })
    )
    findings = @verifier.verify(data)
    assert_empty @verifier.blocking_findings(findings)
    assert_equal %w[digitalocean_droplet.primary digitalocean_droplet.worker], findings.map(&:address)
    findings.each do |finding|
      assert_equal "warning", finding.severity
      assert_equal "OPSD-REL-001", finding.code
      assert_includes finding.message, "changes droplet capacity in-place"
    end

    out, err = verify_plan(data, status: 0)
    assert_empty err
    assert_includes out, "Plan is supported: plan.json"
    assert_includes out, "Warnings:"
    assert_includes out, "[OPSD-REL-001]"
    refute_includes out, "Blocking findings:"
    ["Additive changes: 1", "Updates: 3", "Destructive changes: 0", "Replacements: 0",
     "No-op changes: 2", "Unknown changes: 0"].each do |line|
      assert_includes out.lines(chomp: true), line
    end
  end

  def test_size_changes_on_other_resource_types_do_not_trigger_droplet_warnings
    update = change(["update"], type: "digitalocean_database_cluster", before: { "size" => "a" }, after: { "size" => "b" })
    assert_empty @verifier.verify(plan(update))
  end

  def test_updates_require_before_and_after_objects
    %w[before after].each do |field|
      [:missing, nil, [], "invalid"].each do |value|
        update = change(["update"], before: {}, after: {})
        snapshots = update.fetch("change")
        if value == :missing
          snapshots.delete(field)
        else
          snapshots[field] = value
        end

        findings = @verifier.verify(plan(update))
        assert_equal 1, findings.size, "#{field} = #{value.inspect}"
        finding = findings.first
        assert finding.blocking?
        assert_equal "OPSD-PLAN-INVALID", finding.code
        assert_equal "digitalocean_droplet.primary", finding.address
        assert_includes finding.message, field
      end
    end
  end

  def test_cli_rejects_an_update_with_a_null_after_snapshot
    data = plan(change(["update"], before: { "size" => "small" }, after: nil))
    out, err = verify_plan(data, status: 1)
    assert_includes err, "Plan verification failed: plan.json"
    assert_includes out, "[OPSD-PLAN-INVALID]"
    assert_includes out, "(digitalocean_droplet.primary)"
    refute_includes out, "Plan is supported"
  end

  def test_partial_update_snapshots_do_not_mask_a_later_deletion
    data = plan(
      change(["update"], name: "partial", before: { "size" => "small" }, after: nil),
      change(["delete"], name: "database", type: "digitalocean_database")
    )
    findings = @verifier.verify(data)
    assert_equal %w[OPSD-PLAN-INVALID OPSD-EXIT-001], findings.map(&:code)
    assert_equal %w[digitalocean_droplet.partial digitalocean_database.database], @verifier.blocking_findings(findings).map(&:address)
  end

  def test_missing_rule_metadata_does_not_weaken_destructive_change_diagnostics
    store = Struct.new(:pack) do
      def rule_pack(_name)
        pack
      end
    end
    data = plan(change(["delete"]))
    [nil, { "rules" => [{ "id" => "OPSD-EXIT-001", "summary" => "" }] }].each do |pack|
      verifier = OPSd::PlanVerifier.new(contract_store: store.new(pack))
      finding = verifier.verify(data).fetch(0)
      assert finding.blocking?
      assert_equal "OPSD-EXIT-001", finding.code
      assert_includes finding.message, "Destroying digitalocean_droplet digitalocean_droplet.primary"
      refute_match(/ - \z/, finding.message)
    end
  end

  def test_destructive_and_unknown_actions_block_verification
    cases = [
      [%w[delete], "destructive", "OPSD-EXIT-001", "Destroying"],
      [%w[delete create], "replacements", "OPSD-EXIT-001", "Replacing"],
      [%w[create delete], "replacements", "OPSD-EXIT-001", "Replacing"],
      [%w[forget], "unknown", "OPSD-PLAN-UNKNOWN", 'Unsupported plan action ["forget"]']
    ]
    cases.each do |actions, category, code, message|
      data = plan(change(["create"], name: "new"), change(actions))
      findings = @verifier.verify(data)
      assert_equal 1, findings.size, actions.inspect
      finding = findings.first
      assert_equal "blocking", finding.severity
      assert_equal code, finding.code
      assert_equal "digitalocean_droplet.primary", finding.address
      assert_includes finding.message, message
      assert_equal({ "additive" => 1, category => 1 }, @verifier.change_summary(data).reject { |_, n| n.zero? })

      out, err = verify_plan(data, status: 1)
      assert_includes err, "Plan verification failed: plan.json"
      assert_includes out, "Blocking findings:"
      assert_includes out, "[#{code}] #{message}"
      assert_includes out, "(digitalocean_droplet.primary)"
      refute_includes out, "Plan is supported"
    end
  end

  def test_cli_rejects_incomplete_plans_and_invalid_action_lists
    [plan.merge("complete" => false), plan(change([]))].each do |data|
      out, err = verify_plan(data, status: 1)
      assert_includes err, "Plan verification failed: plan.json"
      assert_includes out, "[OPSD-PLAN-INVALID]"
      refute_includes out, "Plan is supported"
    end
  end

  def test_deleted_blocks_and_replacements_are_blocked_without_the_manifest
    %w[module.kubernetes.digitalocean_kubernetes_cluster.this
       module.postgres.module.cluster.digitalocean_database_cluster.this
       module.mysql.module.cluster.digitalocean_database_cluster.this].each do |address|
      [%w[delete], %w[create delete], %w[delete create]].each do |actions|
        change = { "address" => address, "change" => { "actions" => actions } }
        findings = @verifier.verify("resource_changes" => [change])
        assert_equal [address], findings.select(&:blocking?).map(&:address)
      end
    end
  end

  def test_config_and_plan_verifiers_use_the_same_contract_store
    Dir.mktmpdir("opsd-plan-contract") do |workspace|
      FileUtils.mkdir_p(File.join(workspace, "modules", "digitalocean", "blueprints"))
      FileUtils.mkdir_p(File.join(workspace, "modules", "digitalocean"))
      File.write(File.join(workspace, "modules", "digitalocean", "blueprints", "droplet-single.yaml"), <<~YAML)
        id: droplet-single
        variants:
          - id: vm
            family: droplet
            stack: droplet-single-do-dns
      YAML
      File.write(File.join(workspace, "modules", "digitalocean", "opsd.yaml"), <<~YAML)
        profiles:
          compute:
            droplet:
              - s-1vcpu-1gb
      YAML

      contract_store = OPSd::ContractStore.new(app_root: ROOT)
      template_store = OPSd::TemplateStore.new(
        app_root: ROOT,
        workspace_root: workspace,
        contract_store: contract_store
      )
      config_verifier = OPSd::ConfigVerifier.new(contract_store: contract_store, template_store: template_store)
      plan_verifier = OPSd::PlanVerifier.new(contract_store: contract_store)

      config_rules = contract_store.rule_pack("cost").fetch("rules")
      plan_rules = contract_store.rule_pack("reversibility").fetch("rules")

      config_message = config_verifier.verify(manifest_for_warning).find { |finding| finding.code == "OPSD-COST-001" }.message
      plan_message = plan_verifier.verify(plan(change(["delete"]))).first.message

      assert_includes config_message, config_rules.first["summary"]
      assert_includes plan_message, plan_rules.first["summary"]
    end
  end

  private

  def plan(*changes)
    { "format_version" => "1.0", "resource_changes" => changes }
  end

  def change(actions, type: "digitalocean_droplet", name: "primary", before: nil, after: nil)
    {
      "address" => "#{type}.#{name}", "type" => type, "name" => name, "mode" => "managed",
      "change" => { "actions" => actions, "before" => before, "after" => after }
    }
  end

  def assert_invalid_plan(data, message)
    findings = @verifier.verify(data)
    assert_equal 1, findings.size, data.inspect
    finding = findings.first
    assert finding.blocking?
    assert_equal "OPSD-PLAN-INVALID", finding.code
    assert_equal message, finding.message
    assert_nil finding.address
  end

  def verify_plan(data, status:)
    Dir.mktmpdir("opsd-plan") do |workspace|
      File.write(File.join(workspace, "plan.json"), JSON.generate(data))
      env = { "RUBY_BIN" => RbConfig.ruby, "OPSD_APP_ROOT" => ROOT, "OPSD_WORKSPACE_ROOT" => workspace }
      out, err, result = Open3.capture3(env, CLI, "verify", "plan", "plan.json", chdir: workspace)
      assert_equal status, result.exitstatus, out + err
      [out, err]
    end
  end

  def manifest_for_warning
    OPSd::Manifest.new(
      {
        "apiVersion" => "opsd.io/v2alpha1",
        "kind" => "Environment",
        "metadata" => {
          "name" => "demo",
          "environment" => "development",
          "region" => "fra1",
          "tags" => ["managed-by-opsd"],
          "labels" => {}
        },
        "spec" => {
          "provider" => "digitalocean",
          "origin" => {
            "blueprint" => "droplet-single",
            "variant" => "vm",
            "family" => "droplet",
            "stack" => "droplet-single-do-dns",
            "modules" => {
              "repo" => "local-workspace",
              "version" => "local-workspace",
              "commit" => "abcdef1234567890abcdef1234567890abcdef12"
            }
          },
          "defaults" => {},
          "compute_groups" => [
            {
              "id" => "primary",
              "type" => "vm",
              "role" => "app",
              "replicas" => 1,
              "profile" => "s-1vcpu-1gb",
              "exposure" => {
                "public" => true
              }
            }
          ],
          "nodes" => [],
          "databases" => [],
          "caches" => [],
          "load_balancers" => [],
          "object_storage" => [],
          "cdn_endpoints" => [],
          "policies" => {}
        }
      }
    )
  end
end
