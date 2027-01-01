# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "opsd/manifest"

class ManifestValidationTest < Minitest::Test
  def test_valid_v2_vm_manifest_passes
    manifest = OPSd::Manifest.new(base_v2_manifest, profile_catalog: digitalocean_profile_catalog)

    manifest.validate!
  end

  def test_v2_accepts_layer_plan
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "bootstrap" => { "enabled" => true },
      "infrastructure" => { "enabled" => true },
      "monitoring" => { "enabled" => false },
      "tools" => { "enabled" => false },
      "applications" => { "enabled" => false }
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
    assert_equal true, OPSd::Manifest.new(data).layers.dig("infrastructure", "enabled")
  end

  def test_gateway_requires_a_version_and_both_subnets
    data = kubernetes_manifest
    OPSd::Manifest.new(data).validate!
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = { "enabled" => true }
    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    assert_includes error.errors.join("\n"), "explicit version 1.33 or later"
    assert_includes error.errors.join("\n"), "cluster_subnet and service_subnet"
  end

  def test_v2_accepts_independent_gateway_profiles
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "config").merge!(
      "kubernetes_version" => "1.33.1-do.0",
      "cluster_subnet" => "10.240.0.0/16",
      "service_subnet" => "10.241.0.0/19"
    )
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = {
      "enabled" => true,
      "values" => {
        "public" => { "enabled" => true },
        "private" => { "enabled" => false }
      }
    }
    manifest = OPSd::Manifest.new(data)

    manifest.validate!

    assert_equal true, manifest.kubernetes_gateway_profile_enabled?(profile: "public")
    assert_equal false, manifest.kubernetes_gateway_profile_enabled?(profile: "private")
  end

  def test_v2_accepts_gateway_certificate_configuration
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "config").merge!(
      "kubernetes_version" => "1.33.1-do.0",
      "cluster_subnet" => "10.240.0.0/16",
      "service_subnet" => "10.241.0.0/19"
    )
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = {
      "enabled" => true,
      "values" => {
        "acme" => { "email" => "platform@example.com", "server" => "staging" },
        "public" => { "enabled" => true, "hostname" => "app.example.com" }
      }
    }
    manifest = OPSd::Manifest.new(data)

    manifest.validate!

    assert_equal "app.example.com", manifest.kubernetes_gateway_values.dig("public", "hostname")
  end

  def test_v2_accepts_scoped_external_dns_configuration
    data = kubernetes_manifest
    data.dig("spec", "layers", "infrastructure", "components")["external-dns"] = {
      "enabled" => true,
      "values" => {
        "domain_filters" => ["example.com"],
        "txt_owner_id" => "prod-cluster",
        "token_secret_name" => "dns-api-token"
      }
    }

    manifest = OPSd::Manifest.new(data)
    manifest.validate!

    assert_equal ["example.com"], manifest.kubernetes_external_dns_values.fetch("domain_filters")
  end

  def test_v2_rejects_external_dns_without_domain_filter_or_owner
    data = kubernetes_manifest
    data.dig("spec", "layers", "infrastructure", "components")["external-dns"] = {
      "enabled" => true,
      "values" => { "domain_filters" => [], "txt_owner_id" => "" }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.infrastructure.components.external-dns.values.domain_filters must be a non-empty array"
    assert_includes error.errors, "spec.layers.infrastructure.components.external-dns.values.txt_owner_id must be a unique DNS-like identifier (1-63 characters)"
  end

  def test_v2_rejects_digitalocean_external_dns_for_other_providers
    data = kubernetes_manifest
    data["spec"]["provider"] = "aws"
    data.dig("spec", "layers", "infrastructure", "components")["external-dns"] = {
      "enabled" => true,
      "values" => { "domain_filters" => ["example.com"], "txt_owner_id" => "cluster" }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.infrastructure.components.external-dns is currently supported only for the digitalocean provider"
  end

  def test_v2_accepts_external_secrets_operator_component
    data = kubernetes_manifest
    data.dig("spec", "layers", "infrastructure", "components")["external-secrets"] = {
      "enabled" => true
    }

    manifest = OPSd::Manifest.new(data)
    manifest.validate!

    assert_equal true, manifest.kubernetes_external_secrets_enabled?
  end

  def test_v2_requires_acme_settings_for_gateway_hostname
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "config").merge!(
      "kubernetes_version" => "1.33.1-do.0",
      "cluster_subnet" => "10.240.0.0/16",
      "service_subnet" => "10.241.0.0/19"
    )
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = {
      "enabled" => true,
      "values" => { "public" => { "enabled" => true, "hostname" => "app.example.com" } }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.infrastructure.components.gateway-api.values.acme is required when a Gateway profile has a hostname"
  end

  def test_v2_rejects_gateway_profiles_when_gateway_api_is_disabled
    data = kubernetes_manifest
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = {
      "enabled" => false,
      "values" => { "public" => { "enabled" => true } }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.infrastructure.components.gateway-api.enabled must be true when a Gateway profile is enabled"
  end

  def test_v2_rejects_gateway_profile_enabled_by_provider_override_when_component_is_disabled
    data = kubernetes_manifest
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = {
      "enabled" => false,
      "provider_overrides" => { "digitalocean" => { "values" => { "public" => { "enabled" => true } } } }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.infrastructure.components.gateway-api.enabled must be true when a Gateway profile is enabled"
  end

  def test_v2_rejects_invalid_gateway_profile_configuration
    data = kubernetes_manifest
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = {
      "enabled" => true,
      "values" => { "public" => { "enabled" => "yes" }, "internal" => { "enabled" => true } }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.infrastructure.components.gateway-api.values.public.enabled must be a boolean"
    assert_includes error.errors, "spec.layers.infrastructure.components.gateway-api.values.internal is not supported"
  end

  def test_gateway_validation_keeps_nested_diagnostics_in_profile_order
    data = kubernetes_manifest
    data["spec"]["provider"] = "aws"
    data.dig("spec", "compute_groups", 0, "config").merge!(
      "kubernetes_version" => "1.33.1-do.0",
      "cluster_subnet" => "10.240.0.0/16",
      "service_subnet" => "10.241.0.0/19"
    )
    data.dig("spec", "layers", "infrastructure", "components")["gateway-api"] = {
      "enabled" => true,
      "values" => {
        "public" => "enabled",
        "private" => { "enabled" => "yes", "hostname" => "bad host", "tls_secret_name" => "Bad_Name" },
        "internal" => { "enabled" => true },
        "acme" => {
          "unexpected" => true,
          "email" => "not-an-email",
          "server" => "preview",
          "dns_token_secret_name" => "Bad_Name"
        }
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    prefix = "spec.layers.infrastructure.components.gateway-api"

    assert_equal [
      "#{prefix}.values.internal is not supported",
      "#{prefix}.values.public must be a mapping",
      "#{prefix}.values.private.enabled must be a boolean",
      "#{prefix}.values.private.hostname must be a valid DNS hostname",
      "#{prefix}.values.private.tls_secret_name must be a valid Kubernetes resource name",
      "#{prefix}.values.private.hostname requires the Gateway profile to be enabled",
      "#{prefix}.values.acme.unexpected is not supported",
      "#{prefix}.values.acme.email must be a valid email address",
      "#{prefix}.values.acme.server must be production or staging",
      "#{prefix}.values.acme.dns_token_secret_name must be a valid Kubernetes resource name",
      "#{prefix} is supported only for the digitalocean provider"
    ], error.errors.select { |message| message.start_with?(prefix) }
  end

  def test_kubernetes_gitops_repository_defaults_revision_to_main
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "delivery", "source", "github").delete("revision")
    manifest = OPSd::Manifest.new(data)

    manifest.validate!

    assert_equal(
      {
        "repository_url" => "https://github.com/acme/platform.git",
        "revision" => "main",
        "environment_path" => "environments/production"
      },
      manifest.gitops_repository
    )
  end

  def test_v2_rejects_gitops_repository_url_with_embedded_credentials
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "delivery", "source", "github")["repository_url"] = "https://user:token@github.com/acme/platform.git"

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.compute_groups[0].delivery.source.github.repository_url must be a valid HTTPS or SSH URL without embedded credentials"
  end

  def test_v2_rejects_gitops_environment_path_traversal
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "delivery", "source", "github")["environment_path"] = "environments/../../secrets"

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.compute_groups[0].delivery.source.github.environment_path must be a safe relative path"
  end

  def test_kubernetes_gitops_maps_legacy_github_repository_and_branch
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "delivery", "source", "github").replace(
      "repository" => "acme/platform",
      "branch" => "production"
    )
    manifest = OPSd::Manifest.new(data)

    manifest.validate!

    assert_equal(
      {
        "repository_url" => "https://github.com/acme/platform.git",
        "revision" => "production",
        "environment_path" => "."
      },
      manifest.gitops_repository
    )
  end

  def test_kubernetes_gitops_keeps_legacy_blueprint_placeholders_out_of_render_data
    data = kubernetes_manifest
    data.dig("spec", "compute_groups", 0, "delivery", "source", "github").replace(
      "repository" => "replace-with-your-github-repository",
      "branch" => "main"
    )
    manifest = OPSd::Manifest.new(data)

    manifest.validate!

    assert_nil manifest.gitops_repository
    assert_empty manifest.kubernetes_layer_plan_data
  end

  def test_v2_rejects_unknown_kubernetes_layer
    data = base_v2_manifest
    data["spec"]["layers"] = { "unknown" => {} }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.layers.unknown is not supported"
  end

  def test_v2_rejects_layer_without_enabled_flag
    data = base_v2_manifest
    data["spec"]["layers"] = { "bootstrap" => {} }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.layers.bootstrap.enabled is required"
  end

  def test_v2_rejects_non_boolean_layer_enabled_flag
    data = base_v2_manifest
    data["spec"]["layers"] = { "bootstrap" => { "enabled" => "yes" } }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.layers.bootstrap.enabled must be a boolean"
  end

  def test_v2_accepts_component_selection_and_provider_overrides
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "bootstrap" => {
        "enabled" => true,
        "components" => {
          "root-app-of-apps" => { "enabled" => true }
        }
      },
      "infrastructure" => {
        "enabled" => true,
        "components" => {
          "cluster" => {
            "enabled" => true,
            "values" => {
              "replicas" => 1,
              "labels" => { "managed" => true }
            },
            "provider_overrides" => {
              "digitalocean" => {
                "values" => {
                  "replicas" => 3,
                  "labels" => { "region" => "fra1" }
                }
              }
            }
          }
        }
      }
    }

    manifest = OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog)
    manifest.validate!

    assert_equal(
      {
        "replicas" => 3,
        "labels" => { "provider" => true, "managed" => true, "region" => "fra1" }
      },
      manifest.kubernetes_component_values(
        layer: "infrastructure",
        component: "cluster",
        module_defaults: { "replicas" => 1 },
        provider_defaults: { "labels" => { "provider" => true } }
      )
    )
  end

  def test_v2_accepts_bastion_keys_with_descriptions
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "infrastructure" => {
        "enabled" => true,
        "components" => {
          "bastion" => {
            "enabled" => true,
            "values" => {
              "user" => "bastion",
              "digitalocean_keys" => [{ "ref" => "do-key-id", "description" => "Platform team" }],
              "authorized_keys" => [{ "key" => "ssh-ed25519 AAAA", "description" => "Alice laptop" }],
              "ssh_allow_cidrs" => ["198.51.100.0/24"],
              "control_plane_cidrs" => ["203.0.113.10/32"],
              "egress_preset" => "web"
            }
          }
        }
      }
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_invalid_bastion_key_shape
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "infrastructure" => {
        "enabled" => true,
        "components" => {
          "bastion" => {
            "enabled" => true,
            "values" => {
              "authorized_keys" => [{ "key" => "", "description" => 42 }],
              "egress_preset" => "unrestricted"
            }
          }
        }
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.layers.infrastructure.components.bastion.values.authorized_keys[0].key must be a non-empty string"
    assert_includes error.errors, "spec.layers.infrastructure.components.bastion.values.authorized_keys[0].description must be a string"
    assert_includes error.errors, "spec.layers.infrastructure.components.bastion.values.egress_preset must be one of: open, web, dns_only"
  end

  def test_v2_rejects_enabled_component_in_disabled_layer
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "tools" => {
        "enabled" => false,
        "components" => {
          "ingress" => { "enabled" => true }
        }
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.tools.components.ingress.enabled must be false when its layer is disabled"
  end

  def test_v2_rejects_invalid_component_and_provider_override_shapes
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "tools" => {
        "enabled" => true,
        "components" => {
          "ingress" => {
            "enabled" => "yes",
            "unsupported" => true,
            "values" => [],
            "provider_overrides" => {
              "unknown" => { "values" => [] }
            }
          }
        }
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.tools.components.ingress.unsupported is not supported"
    assert_includes error.errors, "spec.layers.tools.components.ingress.enabled must be a boolean"
    assert_includes error.errors, "spec.layers.tools.components.ingress.values must be a mapping"
    assert_includes error.errors, "spec.layers.tools.components.ingress.provider_overrides.unknown uses an unsupported provider"
    assert_includes error.errors, "spec.layers.tools.components.ingress.provider_overrides.unknown.values must be a mapping"
  end

  def test_v2_rejects_invalid_component_identifier
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "tools" => {
        "enabled" => true,
        "components" => {
          "Ingress Controller" => { "enabled" => false }
        }
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.tools.components.Ingress Controller must be a DNS-like component identifier"
  end

  def test_v2_rejects_non_mapping_layer
    data = base_v2_manifest
    data["spec"]["layers"] = { "tools" => true }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.tools must be a mapping"
  end

  def test_v2_requires_values_in_provider_override
    data = base_v2_manifest
    data["spec"]["layers"] = {
      "tools" => {
        "enabled" => true,
        "components" => {
          "ingress" => {
            "enabled" => true,
            "provider_overrides" => { "digitalocean" => {} }
          }
        }
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.layers.tools.components.ingress.provider_overrides.digitalocean.values is required"
  end

  def test_v2_rejects_invalid_module_commit_pin
    data = base_v2_manifest
    data["spec"]["origin"]["modules"]["commit"] = "not-a-commit"

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }

    assert_includes error.errors, "spec.origin.modules.commit must be a full Git commit SHA"
  end

  def test_manifest_requires_supported_api_version
    data = base_v2_manifest
    data["apiVersion"] = "opsd.io/unsupported"

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "apiVersion must be opsd.io/v2alpha1"
  end

  def test_v2_requires_origin_family_and_stack
    data = base_v2_manifest
    data["spec"]["origin"].delete("family")
    data["spec"]["origin"].delete("stack")

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.origin.family is required"
    assert_includes error.errors, "spec.origin.stack is required"
  end

  def test_v2_requires_known_load_balancer_references
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["attach_to"] = ["missing-lb"]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.compute_groups[0].attach_to references unknown load_balancer=missing-lb"
  end

  def test_v2_requires_known_link_targets
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["links"] = ["missing-db"]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.compute_groups[0].links references unknown target=missing-db"
  end

  def test_v2_rejects_unsupported_digitalocean_vm_profile
    data = base_v2_manifest
    data["spec"]["nodes"][0]["profile"] = "starter"

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.nodes[0].profile=starter is not a supported DigitalOcean vm profile. Use one of: s-1vcpu-1gb, s-1vcpu-2gb, s-2vcpu-4gb"
  end

  def test_v2_rejects_unsupported_database_profile
    data = base_v2_manifest
    data["spec"]["databases"][0]["profile"] = "db-custom"

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.databases[0].profile=db-custom is not a supported DigitalOcean database profile. Use one of: db-s-1vcpu-1gb, db-s-2vcpu-4gb"
  end

  def test_v2_accepts_structured_database_config
    data = base_v2_manifest
    data["spec"]["databases"][0]["config"] = {
      "node_count" => 2,
      "database_name" => "orders",
      "app_user_name" => "orders_app"
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_invalid_structured_database_config
    data = base_v2_manifest
    data["spec"]["databases"][0]["config"] = {"node_count" => 0, "unsupported" => true}

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.databases[0].config.unsupported is not supported"
    assert_includes error.errors, "spec.databases[0].config.node_count must be a positive integer"
  end

  def test_v2_accepts_structured_cache_config
    data = base_v2_manifest
    data["spec"]["caches"][0]["config"] = {
      "node_count" => 2,
      "eviction_policy" => "allkeys-lru"
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_invalid_structured_cache_config
    data = base_v2_manifest
    data["spec"]["caches"][0]["config"] = {"node_count" => 0, "unsupported" => true}

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.caches[0].config.unsupported is not supported"
    assert_includes error.errors, "spec.caches[0].config.node_count must be a positive integer"
  end

  def test_v2_accepts_structured_cdn_config
    data = base_v2_manifest
    data["spec"]["object_storage"] = [{"id" => "assets-main", "profile" => "standard", "visibility" => "private"}]
    data["spec"]["cdn_endpoints"] = [{
      "id" => "cdn-public",
      "origin" => "assets-main",
      "visibility" => "public",
      "config" => {
        "ttl" => 7200,
        "custom_domain" => "cdn.example.com",
        "certificate_name" => "example-com"
      }
    }]

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_invalid_structured_cdn_config
    data = base_v2_manifest
    data["spec"]["object_storage"] = [{"id" => "assets-main", "profile" => "standard", "visibility" => "private"}]
    data["spec"]["cdn_endpoints"] = [{
      "id" => "cdn-public",
      "origin" => "assets-main",
      "visibility" => "public",
      "config" => {"ttl" => 0, "unsupported" => true}
    }]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.cdn_endpoints[0].config.unsupported is not supported"
    assert_includes error.errors, "spec.cdn_endpoints[0].config.ttl must be a positive integer"
  end

  def test_v2_accepts_structured_object_storage_config
    data = base_v2_manifest
    data["spec"]["object_storage"] = [{
      "id" => "assets-main",
      "profile" => "standard",
      "visibility" => "private",
      "config" => {
        "acl" => "private",
        "force_destroy" => false,
        "versioning_enabled" => true
      }
    }]

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_invalid_structured_object_storage_config
    data = base_v2_manifest
    data["spec"]["object_storage"] = [{
      "id" => "assets-main",
      "profile" => "standard",
      "visibility" => "private",
      "config" => {"acl" => "public", "force_destroy" => "false"}
    }]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.object_storage[0].config.acl must be one of: private, public-read"
    assert_includes error.errors, "spec.object_storage[0].config.force_destroy must be a boolean"
  end

  def test_v2_accepts_structured_kubernetes_config
    data = base_v2_manifest
    data["spec"]["origin"].merge!("family" => "kubernetes", "variant" => "kubernetes", "stack" => "kubernetes-basic")
    data["spec"]["compute_groups"][0].delete("image")
    data["spec"]["compute_groups"][0].merge!("type" => "cluster", "role" => "cluster", "profile" => "s-2vcpu-4gb")
    data["spec"]["compute_groups"][0]["config"] = {
      "kubernetes_version" => "1.31.1-do.0",
      "ha" => true,
      "node_size" => "s-4vcpu-8gb",
      "node_count" => 3,
      "create_vpc" => false,
      "vpc_uuid" => "e26a6c58-314c-4a56-b575-8b2f48dcc85f"
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_doks_config_reports_both_errors_without_changing_the_manifest
    data = YAML.safe_load_file(File.expand_path("../examples/kubernetes-environment.yaml", __dir__))
    config = data.dig("spec", "compute_groups", 0, "config")
    config.merge!("node_auto_scale" => true, "node_min_nodes" => 5, "create_vpc" => false)
    config.delete("node_max_nodes")
    config.delete("vpc_uuid")
    before = Marshal.dump(data)
    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    assert error.errors.any? { |message| message.include?("node_min_nodes (5)") && message.include?("node_max_nodes (3)") }
    assert error.errors.any? { |message| message.include?("config.vpc_uuid") && message.include?("config.create_vpc") }
    assert_equal before, Marshal.dump(data)
  end

  def test_v2_rejects_invalid_structured_kubernetes_config
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["type"] = "cluster"
    data["spec"]["compute_groups"][0]["config"] = {"node_count" => 0, "ha" => "true", "unsupported" => true}

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.compute_groups[0].config.unsupported is not supported"
    assert_includes error.errors, "spec.compute_groups[0].config.node_count must be a positive integer"
    assert_includes error.errors, "spec.compute_groups[0].config.ha must be a boolean"
  end

  def test_v2_rejects_protection_for_unsupported_resources
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["lifecycle"] = {"prevent_destroy" => true}
    data["spec"]["databases"][0]["lifecycle"] = {"prevent_destroy" => true}
    data["spec"]["load_balancers"][0]["lifecycle"] = {"prevent_destroy" => true}

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    %w[compute_groups databases load_balancers].each do |section|
      assert error.errors.any? { |message| message.start_with?("spec.#{section}[0].lifecycle.prevent_destroy") }
    end
  end

  def test_v2_rejects_invalid_per_resource_destroy_protection
    data = base_v2_manifest
    data["spec"]["databases"][0]["lifecycle"] = {"prevent_destroy" => "true", "unsupported" => true}

    error = assert_raises(OPSd::Manifest::ValidationError) do
      OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
    end

    assert_includes error.errors, "spec.databases[0].lifecycle.unsupported is not supported"
    assert_includes error.errors, "spec.databases[0].lifecycle.prevent_destroy must be a boolean"
  end

  def test_v2_requires_dns_domain_when_manage_zone_is_false
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["exposure"] = {
      "public" => true,
      "ports" => [80, 443],
      "dns" => {
        "enabled" => true,
        "manage_zone" => false,
        "record" => "api"
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.compute_groups[0].exposure.dns.domain is required when dns is enabled and manage_zone is false"
  end

  def test_v2_requires_priority_for_mx_additional_dns_records
    data = base_v2_manifest
    data["spec"]["load_balancers"][0]["dns"]["records"] = [
      {
        "type" => "MX",
        "name" => "@",
        "value" => "mail.example.com"
      }
    ]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.load_balancers[0].dns.records[0].priority is required for MX records"
  end

  def test_v2_allows_multiple_forwarding_rules_for_a_load_balancer
    data = base_v2_manifest
    data["spec"]["load_balancers"][0].delete("protocol")
    data["spec"]["load_balancers"][0].delete("port")
    data["spec"]["load_balancers"][0].delete("target_port")
    data["spec"]["load_balancers"][0]["forwarding_rules"] = [
      {
        "entry_protocol" => "http",
        "entry_port" => 80,
        "target_protocol" => "http",
        "target_port" => 8080
      },
      {
        "entry_protocol" => "https",
        "entry_port" => 443,
        "target_protocol" => "http",
        "target_port" => 8080
      }
    ]
    data["spec"]["load_balancers"][0]["tls"] = {
      "certificate" => {
        "mode" => "existing",
        "name" => "example-com"
      }
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_allows_tcp_and_udp_forwarding_rules
    data = base_v2_manifest
    load_balancer = data["spec"]["load_balancers"][0]
    load_balancer.delete("protocol")
    load_balancer.delete("port")
    load_balancer.delete("target_port")
    load_balancer["forwarding_rules"] = [
      {
        "entry_protocol" => "tcp",
        "entry_port" => 5432,
        "target_protocol" => "tcp",
        "target_port" => 5432
      },
      {
        "entry_protocol" => "udp",
        "entry_port" => 51820,
        "target_protocol" => "udp",
        "target_port" => 51820
      }
    ]

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_unsupported_load_balancer_protocol
    data = base_v2_manifest
    data["spec"]["load_balancers"][0]["protocol"] = "icmp"

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.load_balancers[0].protocol must be one of: http, https, tcp, udp"
  end

  def test_v2_allows_https_forwarding_rules_with_managed_certificate
    data = base_v2_manifest
    load_balancer = data["spec"]["load_balancers"][0]
    load_balancer.delete("protocol")
    load_balancer.delete("port")
    load_balancer.delete("target_port")
    load_balancer["forwarding_rules"] = [
      {
        "entry_protocol" => "https",
        "entry_port" => 443,
        "target_protocol" => "http",
        "target_port" => 8080
      }
    ]
    load_balancer["tls"] = {
      "certificate" => {
        "mode" => "managed",
        "name" => "example-com",
        "domains" => ["example.com"]
      }
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_requires_a_certificate_for_https_forwarding_rules
    data = base_v2_manifest
    load_balancer = data["spec"]["load_balancers"][0]
    load_balancer.delete("protocol")
    load_balancer.delete("port")
    load_balancer.delete("target_port")
    load_balancer["forwarding_rules"] = [
      {
        "entry_protocol" => "https",
        "entry_port" => 443,
        "target_protocol" => "http",
        "target_port" => 8080
      }
    ]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.load_balancers[0].tls.certificate is required for HTTPS forwarding rules"
  end

  def test_v2_allows_a_dns_records_targeting_a_node_by_reference
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["exposure"] = {
      "public" => true,
      "ports" => [80, 443],
      "dns" => {
        "enabled" => true,
        "record" => "api",
        "target_ref" => "bastion-1",
        "records" => [
          {
            "type" => "A",
            "name" => "bastion",
            "target_ref" => "bastion-1"
          }
        ]
      }
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_unknown_dns_target_references
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["exposure"] = {
      "public" => true,
      "ports" => [80, 443],
      "dns" => {
        "enabled" => true,
        "record" => "api",
        "target_ref" => "missing-node"
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.compute_groups[0].exposure.dns.target_ref references unknown node=missing-node"
  end

  def test_v2_rejects_target_ref_for_non_a_dns_records
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["exposure"] = {
      "public" => true,
      "dns" => {
        "enabled" => true,
        "record" => "api",
        "records" => [
          {
            "type" => "MX",
            "name" => "@",
            "target_ref" => "bastion-1",
            "priority" => 10
          }
        ]
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.compute_groups[0].exposure.dns.records[0].target_ref is not supported for MX records"
  end

  def test_v2_allows_security_egress_preset
    data = base_v2_manifest
    data["spec"]["security"] = {
      "egress" => {
        "preset" => "web"
      }
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_unknown_security_egress_preset
    data = base_v2_manifest
    data["spec"]["security"] = {
      "egress" => {
        "preset" => "chatty"
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.security.egress.preset must be one of: open, web, dns_only"
  end

  def test_v2_allows_a_reserved_ip_for_a_public_node
    data = base_v2_manifest
    data["spec"]["nodes"] = [
      {
        "id" => "bastion-1",
        "type" => "vm",
        "role" => "bastion",
        "profile" => "s-1vcpu-1gb",
        "image" => "ubuntu-24-04",
        "exposure" => {
          "public" => true,
          "reserved_ip" => true,
          "ports" => [22]
        }
      }
    ]

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_a_reserved_ip_for_a_private_node
    data = base_v2_manifest
    data["spec"]["nodes"] = [
      {
        "id" => "bastion-1",
        "type" => "vm",
        "role" => "bastion",
        "profile" => "s-1vcpu-1gb",
        "image" => "ubuntu-24-04",
        "exposure" => {
          "public" => false,
          "reserved_ip" => true
        }
      }
    ]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.nodes[0].exposure.reserved_ip requires exposure.public=true"
  end

  def test_v2_allows_raw_cloud_init_bootstrap_user_data
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["delivery"] = {
      "mode" => "bootstrap",
      "bootstrap" => {
        "cloud_init_user" => "opsd",
        "ssh_keys" => ["ssh-key-id"],
        "ssh_authorized_keys" => ["ssh-ed25519 AAAA... opsd@example"],
        "user_data" => "#cloud-config\npackages:\n  - curl\n"
      }
    }

    OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate!
  end

  def test_v2_rejects_non_string_cloud_init_bootstrap_user_data
    data = base_v2_manifest
    data["spec"]["compute_groups"][0]["delivery"] = {
      "mode" => "bootstrap",
      "bootstrap" => {
        "user_data" => ["#cloud-config"]
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data, profile_catalog: digitalocean_profile_catalog).validate! }

    assert_includes error.errors, "spec.compute_groups[0].delivery.bootstrap.user_data must be a string"
  end

  def test_invalid_resource_collections_report_all_missing_arrays_in_order
    data = base_v2_manifest
    data["spec"].delete("compute_groups")
    data["spec"]["nodes"] = "invalid"
    data["spec"]["databases"] = {}

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    assert_equal [
      "spec.compute_groups must be an array",
      "spec.nodes must be an array",
      "spec.databases must be an array"
    ], error.errors
  end

  def test_non_mapping_entries_do_not_interrupt_other_validations
    data = base_v2_manifest
    data["spec"]["nodes"] = [nil]
    data["spec"]["load_balancers"].first["forwarding_rules"] = [nil]

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    assert_includes error.errors, "spec.nodes[0] must be a mapping"
    assert_includes error.errors, "spec.load_balancers[0].forwarding_rules[0] must be a mapping"
  end

  def test_invalid_provider_override_does_not_hide_component_errors
    data = kubernetes_manifest
    data["spec"]["layers"]["infrastructure"] = {
      "enabled" => true,
      "components" => {
        "external-dns" => { "enabled" => true, "provider_overrides" => { "digitalocean" => "invalid" } }
      }
    }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    prefix = "spec.layers.infrastructure.components.external-dns"
    assert_includes error.errors, "#{prefix}.provider_overrides.digitalocean must be a mapping"
    assert_includes error.errors, "#{prefix}.values.domain_filters must be a non-empty array"
  end

  def test_service_configuration_fields_stay_scoped_to_their_resource
    data = base_v2_manifest
    data["spec"]["databases"].first["config"] = { "eviction_policy" => "allkeys-lru", "node_count" => 0 }
    data["spec"]["caches"].first["config"] = { "database_name" => "app" }

    error = assert_raises(OPSd::Manifest::ValidationError) { OPSd::Manifest.new(data).validate! }
    assert_equal [
      "spec.databases[0].config.eviction_policy is not supported",
      "spec.databases[0].config.node_count must be a positive integer",
      "spec.caches[0].config.database_name is not supported"
    ], error.errors
  end

  private

  def kubernetes_manifest
    YAML.load_file(File.expand_path("../examples/kubernetes-environment.yaml", __dir__))
  end

  def base_v2_manifest
    {
      "apiVersion" => "opsd.io/v2alpha1",
      "kind" => "Environment",
      "metadata" => {
        "name" => "demo-v2",
        "environment" => "production",
        "region" => "fra1",
        "tags" => ["managed-by-opsd"],
        "labels" => {}
      },
      "spec" => {
        "provider" => "digitalocean",
        "origin" => {
          "blueprint" => "kubernetes-foundation",
          "variant" => "vm",
          "family" => "droplet",
          "stack" => "droplet-managed-postgres",
          "modules" => {
            "repo" => "https://github.com/opsd-io/modules-digitalocean.git",
            "version" => "v1.0.0",
            "commit" => "abcdef1234567890abcdef1234567890abcdef12"
          }
        },
        "defaults" => {
          "project" => "demo-v2",
          "network" => "shared",
          "dns_zone" => "example.com"
        },
        "compute_groups" => [
          {
            "id" => "api-public",
            "type" => "vm",
            "role" => "api",
            "replicas" => 2,
            "profile" => "s-1vcpu-1gb",
            "image" => "ubuntu-24-04",
            "port" => 8080,
            "attach_to" => ["lb-public"],
            "links" => ["db-main", "cache-main"],
            "network" => {
              "vpc" => "shared",
              "firewall" => "public"
            },
            "delivery" => {
              "mode" => "bootstrap",
              "source" => {
                "mode" => "external"
              },
              "bootstrap" => {
                "cloud_init_user" => "opsd",
                "ssh_keys" => ["ssh-key-id"]
              }
            },
            "metadata" => {
              "tags" => [],
              "labels" => {}
            }
          }
        ],
        "nodes" => [
          {
            "id" => "bastion-1",
            "type" => "vm",
            "role" => "bastion",
            "profile" => "s-1vcpu-1gb",
            "image" => "ubuntu-24-04",
            "network" => {
              "vpc" => "shared",
              "firewall" => "public"
            },
            "exposure" => {
              "public" => true,
              "ports" => [22]
            }
          }
        ],
        "databases" => [
          {
            "id" => "db-main",
            "engine" => "postgres",
            "profile" => "db-s-1vcpu-1gb",
            "version" => "16"
          }
        ],
        "caches" => [
          {
            "id" => "cache-main",
            "engine" => "valkey",
            "profile" => "db-s-1vcpu-1gb"
          }
        ],
        "load_balancers" => [
          {
            "id" => "lb-public",
            "visibility" => "public",
            "protocol" => "http",
            "port" => 80,
            "target_port" => 8080,
            "dns" => {
              "enabled" => true,
              "domain" => "example.com",
              "record" => "api",
              "records" => [
                {
                  "type" => "MX",
                  "name" => "@",
                  "value" => "mail.example.com",
                  "priority" => 10
                }
              ]
            }
          }
        ],
        "object_storage" => [],
        "cdn_endpoints" => [],
        "policies" => {
          "drift_detection" => "strict",
          "managed_output" => true
        }
      }
    }
  end

  def digitalocean_profile_catalog
    {
      "compute" => {
        "droplet" => %w[s-1vcpu-1gb s-1vcpu-2gb s-2vcpu-4gb],
        "kubernetes" => %w[s-2vcpu-4gb]
      },
      "databases" => {
        "postgres" => %w[db-s-1vcpu-1gb db-s-2vcpu-4gb],
        "mysql" => %w[db-s-1vcpu-1gb db-s-2vcpu-4gb]
      },
      "caches" => {
        "valkey" => %w[db-s-1vcpu-1gb db-s-2vcpu-4gb]
      },
      "object_storage" => {
        "spaces" => %w[standard]
      }
    }
  end
end
