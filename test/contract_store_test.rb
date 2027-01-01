# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "yaml"
require "minitest/autorun"
require "opsd/contract_store"

class ContractStoreTest < Minitest::Test
  def test_loads_machine_readable_contract_from_docs
    store = OPSd::ContractStore.new(app_root: File.expand_path("..", __dir__))

    assert_equal 1, store.contract_version
    assert_equal "opsd.io/v2alpha1", store.contract["api_version"]
    assert_equal "Environment", store.contract["kind"]
    assert_equal "reference", store.provider_model("digitalocean").fetch("status")
    assert_includes store.provider_model("digitalocean").fetch("required_spec_keys"), "compute_groups"
    assert_equal "placeholder", store.provider_model("aws").fetch("status")
    assert_equal "placeholder", store.provider_model("azure").fetch("status")
    assert_equal "placeholder", store.provider_model("gcp").fetch("status")
    assert_includes store.active_provider_names, "digitalocean"
    assert_equal [], store.supported_path_ids("aws")
    assert_includes store.supported_path_ids("digitalocean"), "digitalocean-reference-droplet-single"
    assert_includes store.lifecycle_provider_module("digitalocean").dig("versions", "supported"), "v0.3.0"
    assert_includes store.lifecycle_opentofu.dig("versions", "supported"), "1.12.6"
    assert_includes store.lifecycle_managed_policies.dig("versions", "supported"), "2"

    security = store.rule_pack("security")
    assert_equal 1, security.fetch("version")
    assert_includes security.fetch("rules").map { |rule| rule["id"] }, "OPSD-SEC-001"
    assert_includes security.fetch("rules").map { |rule| rule["id"] }, "OPSD-SEC-002"
    assert_includes security.fetch("rules").map { |rule| rule["id"] }, "OPSD-SEC-003"
  end

  def test_missing_contract_file_raises_a_clear_error
    Dir.mktmpdir("opsd-contract-store") do |root|
      store = OPSd::ContractStore.new(app_root: root)

      error = assert_raises(OPSd::ContractStore::ContractError) { store.contract }

      assert_includes error.errors.first, "contract file not found"
    end
  end

  def test_invalid_contract_reports_required_and_nested_fields_in_stable_order
    Dir.mktmpdir("opsd-contract-store") do |root|
      write_contract(root, {
        "contract_version" => nil,
        "name" => "",
        "api_version" => nil,
        "kind" => "",
        "manifest" => {
          "required_top_level_keys" => {},
          "metadata" => [],
          "provider_models" => { "digitalocean" => [] }
        },
        "rule_packs" => { "security" => [] },
        "lifecycle" => { "opentofu" => [] }
      })

      error = assert_raises(OPSd::ContractStore::ContractError) do
        OPSd::ContractStore.new(app_root: root).contract
      end

      assert_equal [
        "contract_version is required",
        "name is required",
        "api_version is required",
        "kind is required",
        "manifest.required_top_level_keys must be an array",
        "manifest.metadata must be a mapping",
        "manifest.provider_models.digitalocean must be a mapping",
        "rule_packs.security must be a mapping",
        "lifecycle.opentofu must be a mapping"
      ], error.errors
    end
  end

  def test_non_mapping_contract_root_has_a_single_error
    Dir.mktmpdir("opsd-contract-store") do |root|
      write_contract(root, ["not", "a", "mapping"])

      error = assert_raises(OPSd::ContractStore::ContractError) do
        OPSd::ContractStore.new(app_root: root).contract
      end

      assert_equal ["contract root must be a YAML mapping"], error.errors
    end
  end

  def test_non_mapping_lifecycle_reports_a_clear_error
    Dir.mktmpdir("opsd-contract-store") do |root|
      write_contract(root, {
        "contract_version" => 1,
        "name" => "OPSd",
        "api_version" => "opsd.io/v2alpha1",
        "kind" => "Environment",
        "manifest" => { "required_top_level_keys" => [], "metadata" => {}, "provider_models" => {} },
        "rule_packs" => {},
        "lifecycle" => []
      })

      error = assert_raises(OPSd::ContractStore::ContractError) do
        OPSd::ContractStore.new(app_root: root).contract
      end

      assert_equal ["lifecycle must be a mapping"], error.errors
    end
  end

  def test_optional_provider_and_lifecycle_contract_fields_keep_safe_defaults
    Dir.mktmpdir("opsd-contract-store") do |root|
      write_contract(root, {
        "contract_version" => 1,
        "name" => "OPSd",
        "api_version" => "opsd.io/v2alpha1",
        "kind" => "Environment",
        "manifest" => {
          "required_top_level_keys" => [],
          "metadata" => {},
          "provider_models" => {
            "digitalocean" => { "supported_paths" => ["invalid entry", { "id" => "reference-path" }] }
          }
        },
        "rule_packs" => {}
      })
      store = OPSd::ContractStore.new(app_root: root)

      assert_equal "reference", store.provider_status("digitalocean")
      assert_nil store.provider_status("missing")
      assert_equal ["reference-path"], store.supported_path_ids("digitalocean")
      assert_empty store.lifecycle
      assert_empty store.lifecycle_provider_modules
    end
  end

  private

  def write_contract(root, data)
    FileUtils.mkdir_p(File.join(root, "docs"))
    File.write(File.join(root, "docs", "contract.yaml"), YAML.dump(data))
  end
end
