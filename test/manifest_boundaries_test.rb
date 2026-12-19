# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/cli"
require_relative "support/cli_workspace"

class ManifestBoundariesTest < Minitest::Test
  include CliWorkspace

  def test_gitops_source_must_identify_a_github_repository
    data = kubernetes_manifest
    delivery = data.dig("spec", "compute_groups", 0, "delivery")
    [nil, { "mode" => "gitlab" }, { "mode" => "github" }].each do |source|
      delivery["source"] = source
      assert_invalid(data, "spec.compute_groups[0].delivery.source")
    end
    [{ "branch" => "main" }, { "repository" => "owner-only" }, { "repository" => "org/project/extra" }].each do |github|
      delivery["source"]["github"] = github
      assert_invalid(data, "spec.compute_groups[0].delivery.source.github.repository")
    end
  end

  def test_gitops_placeholder_cannot_hide_invalid_paths
    data = kubernetes_manifest
    github(data).replace("repository" => "replace-with-your-github-repository", "branch" => "main",
                         "environment_path" => "../outside")
    assert_invalid(data, "github.environment_path")
  end

  def test_gitops_ssh_and_root_path_round_trip_without_rewriting_the_revision
    data = kubernetes_manifest
    github(data).merge!("repository_url" => "ssh://git@example.test:2222/team/project.git",
                        "environment_path" => ".", "revision" => "release/0.4")
    manifest = OPSd::Manifest.new(data)
    manifest.validate!
    assert_equal github(data), manifest.gitops_repository
  end

  def test_gitops_rejects_bad_urls_without_echoing_credentials
    data = kubernetes_manifest
    ["http://example.test/team/app", "https:///team/app", "https://example.test/", "not a URL",
     "https://example.test/team/app?token=synthetic-secret", "https://example.test/team/app#branch",
     "ssh://git:synthetic-secret@example.test/team/app"].each do |url|
      github(data)["repository_url"] = url
      error = assert_invalid(data, "github.repository_url")
      refute_includes error.errors.join, "synthetic-secret"
    end
  end

  def test_gitops_rejects_malformed_paths_and_collects_other_errors
    data = kubernetes_manifest
    [nil, "", "/absolute", "env//prod", "env/"].each do |path|
      github(data)["environment_path"] = path
      assert_invalid(data, "github.environment_path")
    end
    github(data).merge!("revision" => " ", "unknown_field" => "value")
    assert_invalid(data, "github.environment_path", "github.revision", "github.unknown_field")
  end

  def test_workload_port_is_checked_even_with_independent_ingress_ports
    data = supported_manifest
    group = data.dig("spec", "compute_groups", 0)
    group["exposure"] = { "public" => true, "ports" => [443] }
    group["port"] = 65_535
    OPSd::Manifest.new(data).validate!
    [0, 65_536, "8080"].each do |port|
      group["port"] = port
      assert_invalid(data, "spec.compute_groups[0].port")
    end
  end

  def test_public_droplet_requires_valid_ports_and_one_replica_for_a_reserved_ip
    data = supported_manifest
    group = data.dig("spec", "compute_groups", 0)
    exposure = group["exposure"] = { "public" => true, "reserved_ip" => true, "ports" => [1, 65_535] }
    OPSd::Manifest.new(data).validate!
    group["replicas"] = 2
    assert_invalid(data, "exposure.reserved_ip requires replicas=1")
    group["replicas"] = 1
    [nil, [], "443", [0], [false], [65_536]].each do |ports|
      exposure["ports"] = ports
      assert_invalid(data, "exposure.ports")
    end
  end

  def test_reserved_ip_is_not_a_cluster_option
    data = kubernetes_manifest
    group = data.dig("spec", "compute_groups", 0)
    group["exposure"] = { "public" => true, "reserved_ip" => true }
    assert_invalid(data, "exposure.reserved_ip is supported only for droplet resources")
  end

  def test_load_balancer_ports_are_bounded_in_both_rule_formats
    data = supported_manifest
    lb = load_balancer(data)
    lb.merge!("protocol" => "tcp", "port" => 1, "target_port" => 65_535)
    OPSd::Manifest.new(data).validate!
    lb.merge!("port" => 65_536, "target_port" => 65_536)
    assert_invalid(data, "load_balancers[0].port", "load_balancers[0].target_port")

    rule = { "entry_protocol" => "udp", "entry_port" => 65_535, "target_protocol" => "udp", "target_port" => 1 }
    load_balancer(data)["forwarding_rules"] = [rule]
    OPSd::Manifest.new(data).validate!
    rule.merge!("entry_port" => 65_536, "target_port" => 65_536)
    assert_invalid(data, "forwarding_rules[0].entry_port", "forwarding_rules[0].target_port")
  end

  def test_malformed_forwarding_rules_cannot_fall_back_to_legacy_ports
    data = supported_manifest
    lb = load_balancer(data)
    lb.merge!("protocol" => "http", "port" => 80, "target_port" => 8080)
    [false, [], [nil]].each do |rules|
      lb["forwarding_rules"] = rules
      assert_invalid(data, "load_balancers[0].forwarding_rules")
    end
    lb["forwarding_rules"] = [{ "entry_protocol" => "tcp", "entry_port" => 80,
                                 "target_protocol" => "tcp", "target_port" => 8080 },
                               { "entry_protocol" => "", "entry_port" => 0, "target_port" => -1 }]
    assert_invalid(data, "forwarding_rules[1].entry_protocol", "forwarding_rules[1].target_protocol",
                   "forwarding_rules[1].entry_port", "forwarding_rules[1].target_port")
  end

  def test_https_in_a_later_forwarding_rule_still_requires_a_certificate
    data = supported_manifest
    lb = load_balancer(data)
    http = { "entry_protocol" => "http", "entry_port" => 80, "target_protocol" => "http", "target_port" => 8080 }
    lb["forwarding_rules"] = [http, http.merge("entry_protocol" => "HTTPS", "entry_port" => 443)]
    assert_invalid(data, "tls.certificate is required")
    lb["tls"] = { "certificate" => { "mode" => "existing", "name" => "production" } }
    OPSd::Manifest.new(data).validate!
  end

  def test_https_existing_certificate_does_not_require_managed_domains
    data = supported_manifest
    lb = load_balancer(data)
    lb.merge!("protocol" => "https", "port" => 443, "target_port" => 8080)
    [nil, false, {}, { "certificate" => "name" }].each do |tls|
      lb["tls"] = tls
      assert_invalid(data, "load_balancers[0].tls")
    end
    cert = { "mode" => "existing", "name" => "production" }
    lb["tls"] = { "certificate" => cert }
    OPSd::Manifest.new(data).validate!
    cert["domains"] = "example.test"
    assert_invalid(data, "tls.certificate.domains")
    cert.merge!("mode" => "managed", "domains" => [])
    assert_invalid(data, "tls.certificate.domains")
    cert.merge!("mode" => "unknown", "name" => "")
    assert_invalid(data, "tls.certificate.mode", "tls.certificate.name")
  end

  def test_dns_records_report_each_invalid_index_and_disallow_node_targets_on_balancers
    data = supported_manifest
    lb = load_balancer(data)
    lb.merge!("protocol" => "http", "port" => 80, "target_port" => 8080)
    dns = lb["dns"] = { "enabled" => true, "records" => "bad" }
    assert_invalid(data, "dns.record is required", "dns.records must be an array")
    dns.merge!("record" => "api", "records" => [false, { "type" => "A", "name" => "web" },
                                                { "type" => "A", "name" => "app", "target_ref" => "primary" },
                                                { "type" => "MX", "name" => "@", "priority" => -1 }])
    assert_invalid(data, "records[0] must be a mapping", "records[1].value or target_ref",
                   "records[2].target_ref is not supported", "records[3].value", "records[3].priority")
  end

  def test_broken_references_across_resource_types_are_reported_together
    data = supported_manifest
    spec = data.fetch("spec")
    spec["object_storage"] = [{ "id" => "primary", "profile" => "standard", "visibility" => "private" }]
    spec["cdn_endpoints"] = [{ "id" => "edge", "origin" => "missing", "visibility" => "public" }]
    assert_invalid(data, "resource id=primary is defined more than once", "cdn_endpoints[0].origin")
    spec["object_storage"].first["id"] = "assets"
    spec["cdn_endpoints"].first["origin"] = "assets"
    OPSd::Manifest.new(data).validate!
  end

  def test_explicit_gitops_url_takes_precedence_over_the_old_placeholder
    data = kubernetes_manifest
    github(data)["repository"] = "replace-with-your-github-repository"
    manifest = OPSd::Manifest.new(data)
    manifest.validate!
    assert_equal "https://github.com/acme/platform.git", manifest.gitops_repository["repository_url"]
    github(data)["repository_url"] = "invalid"
    assert_invalid(data, "github.repository_url")
  end

  def test_invalid_port_stops_validation_and_render_before_writing_any_files
    Dir.mktmpdir do |dir|
      write_workspace_fixtures(dir)
      with_opsd_env(dir) do
        data = supported_manifest
        data.dig("spec", "compute_groups", 0)["exposure"] = { "public" => true, "ports" => [443, 65_536] }
        path = File.join(dir, "bad.yaml")
        output = File.join(dir, "live")
        source = YAML.dump(data)
        File.write(path, source)
        [%W[validate manifest #{path}], %W[render manifest #{path} --output #{output}]].each do |args|
          _, err = capture_io { assert_equal 1, assert_raises(SystemExit) { OPSd::CLI.run(args) }.status }
          assert_includes err, "spec.compute_groups[0].exposure.ports[1]"
          assert_equal source, File.binread(path)
          refute File.exist?(output)
          refute File.exist?(File.join(dir, "opsd.lock.yaml"))
        end
      end
    end
  end

  private

  def kubernetes_manifest
    YAML.safe_load_file(File.expand_path("../examples/kubernetes-environment.yaml", __dir__))
  end

  def github(data)
    data.dig("spec", "compute_groups", 0, "delivery", "source", "github")
  end

  def load_balancer(data)
    lb = { "id" => "web", "visibility" => "public" }
    data["spec"]["load_balancers"] = [lb]
    lb
  end

  def assert_invalid(data, *messages)
    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    messages.each do |expected|
      assert error.errors.any? { |message| message.include?(expected) }, "#{expected} missing from #{error.errors}"
    end
    error
  end
end
