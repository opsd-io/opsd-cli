# frozen_string_literal: true

require "minitest/autorun"
require "opsd/contract_store"
require "opsd/lifecycle_verifier"

class LifecycleVerifierTest < Minitest::Test
  def setup
    store = OPSd::ContractStore.new(app_root: File.expand_path("..", __dir__))
    @verifier = OPSd::LifecycleVerifier.new(contract_store: store)
    @snapshot = { "provider" => "digitalocean", "provider_version" => "v0.3.0",
                  "tofu_version" => "1.12.6", "policy_version" => "2" }
  end

  def test_supported_versions
    assert_equal %w[supported supported supported], statuses(@snapshot)
    assert_empty @verifier.verify(@snapshot)
  end

  def test_deprecated_version_has_a_known_upgrade_path
    snapshot = @snapshot.merge("policy_version" => "1")
    assert_equal %w[supported supported deprecated], statuses(snapshot)
    finding = @verifier.verify(snapshot).fetch(0)
    refute finding.blocking?
    assert_equal "OPSD-LIFECYCLE-DEPRECATED", finding.code
    assert_equal "2", finding.upgrade_path
  end

  def test_unknown_versions_require_an_exact_match
    { "provider_version" => %w[0.3.0 v0.3.0-rc1 v1.0.0 main], "tofu_version" => %w[v1.12.6 1.12 1.12.7] }.each do |key, versions|
      versions.each do |version|
        snapshot = @snapshot.merge(key => version)
        assert_includes statuses(snapshot), "unknown"
        finding = @verifier.verify(snapshot).fetch(0)
        assert finding.blocking?
        assert_equal "OPSD-LIFECYCLE-UNKNOWN-VERSION", finding.code
        assert_equal version, finding.version
        assert_nil finding.upgrade_path
      end
    end
  end

  def test_missing_component_and_version_remain_distinct
    snapshot = @snapshot.merge("provider" => "unknown", "tofu_version" => nil)
    assert_equal %w[unavailable missing supported], statuses(snapshot)
    assert_equal %w[OPSD-LIFECYCLE-UNKNOWN-COMPONENT OPSD-LIFECYCLE-MISSING], @verifier.verify(snapshot).map(&:code)
  end

  def test_known_unsupported_version_without_an_upgrade_path
    snapshot = @snapshot.merge("tofu_version" => "1.10.0")
    assert_equal %w[supported unsupported supported], statuses(snapshot)
    finding = @verifier.verify(snapshot).fetch(0)
    assert finding.blocking?
    assert_equal "OPSD-LIFECYCLE-UPGRADE-MISSING", finding.code
    assert_nil finding.upgrade_path
  end

  private

  def statuses(snapshot)
    @verifier.summary(snapshot).map { |component| component.fetch("status") }
  end
end
