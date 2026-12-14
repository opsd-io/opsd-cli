# frozen_string_literal: true

require "fileutils"
require "yaml"

module CliWorkspace
  private

  def write_workspace_fixtures(workspace)
    FileUtils.mkdir_p(File.join(workspace, "modules", "digitalocean", "blueprints"))
    FileUtils.mkdir_p(File.join(workspace, "modules", "digitalocean"))

    File.write(File.join(workspace, "modules", "digitalocean", "blueprints", "droplet-single.yaml"), <<~YAML)
      id: droplet-single
      title: Droplet Single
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
        databases:
          postgres:
            - db-s-1vcpu-1gb
        caches:
          valkey:
            - db-s-1vcpu-1gb
        object_storage:
          spaces:
            - standard
      addons:
        databases:
          - postgres
        caches:
          - valkey
        object_storage:
          - spaces
        cdn_endpoints:
          - cdn
        load_balancers:
          - public
          - private
        nodes:
          - vm
    YAML
  end

  def supported_manifest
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
        "defaults" => {
          "project" => "demo",
          "network" => "shared"
        },
        "compute_groups" => [
          {
            "id" => "primary",
            "type" => "vm",
            "role" => "app",
            "replicas" => 1,
            "profile" => "s-1vcpu-1gb"
          }
        ],
        "nodes" => [],
        "databases" => [],
        "caches" => [],
        "load_balancers" => [],
        "object_storage" => [],
        "cdn_endpoints" => [],
        "policies" => {
          "drift_detection" => "strict",
          "managed_output" => true
        }
      }
    }
  end

  def with_opsd_env(workspace)
    previous_app_root = ENV["OPSD_APP_ROOT"]
    previous_workspace_root = ENV["OPSD_WORKSPACE_ROOT"]
    previous_profile = ENV["OPSD_PROFILE"]

    ENV["OPSD_APP_ROOT"] = File.expand_path("../..", __dir__)
    ENV["OPSD_WORKSPACE_ROOT"] = workspace
    ENV["OPSD_PROFILE"] = "test"

    config_path = File.join(workspace, ".opsd", "config")
    FileUtils.mkdir_p(File.dirname(config_path))
    File.write(config_path, YAML.dump("profiles" => { "test" => { "provider" => "digitalocean" } }))

    yield
  ensure
    ENV["OPSD_APP_ROOT"] = previous_app_root
    ENV["OPSD_WORKSPACE_ROOT"] = previous_workspace_root
    ENV["OPSD_PROFILE"] = previous_profile
  end
end
