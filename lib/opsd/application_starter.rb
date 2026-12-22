# frozen_string_literal: true

require "pathname"
require_relative "manifest"
require_relative "manifest_yaml"

module OPSd
  # The examples are complete, editable inputs. No application-specific rendering
  # or access to the user's current cluster is needed to start a new workspace.
  class ApplicationStarter
    EXAMPLES = {
      "internal" => "internal", "public" => "frontend",
      "managed-database" => "catalog", "stateful" => "shop"
    }.freeze
    IGNORE = <<~TEXT
      /.opsd/
      /modules/
      /preview/
      .terraform/
      *.tfstate*
      *.tfplan
      *.tar.gz
      .env
      .env.*
      /secrets/
    TEXT

    def initialize(root)
      @examples = Pathname(root).join("examples", "applications")
    end

    def create(pattern, destination, managed: false)
      example = EXAMPLES.fetch(pattern) { raise "Unknown application pattern. Choose #{EXAMPLES.keys.join(', ')}." }
      raise "--managed-database requires stateful" if managed && pattern != "stateful"

      source = @examples.join("#{example}#{'-managed' if managed}.yaml")
      manifest = Manifest.new(ManifestYaml.load_file(source))
      manifest.validate!
      resources = prerequisites(manifest)
      project = Pathname(destination)
      # mkdir is exclusive. Never merge into an existing workspace or follow a destination symlink.
      Dir.mkdir(project, 0o700)
      project.join("environment.yaml").write(source.read)
      project.join(".gitignore").write(IGNORE)
      project.join("prerequisites.yaml").write(YAML.dump_stream(*resources)) unless resources.empty?
      project
    rescue Errno::EEXIST
      raise "Destination already exists: #{destination}. Choose a new directory."
    end

    private

    # These are initial, reviewable examples kept outside Argo CD's prune scope.
    # A referenced Secret must come from the operator, never from this command.
    def prerequisites(manifest)
      apps = manifest.kubernetes_component_values(layer: "applications", component: "web-app").fetch("workloads")
      namespaces = apps.values.map { |app| app.fetch("namespace", "default") }
      namespaces << "monitoring" if manifest.kubernetes_component_enabled?(layer: "monitoring", component: "kube-prometheus-stack")
      resources = (namespaces.uniq - ["default"]).map do |name|
        { "apiVersion" => "v1", "kind" => "Namespace", "metadata" => { "name" => name } }
      end
      apps.each_value do |app|
        claim = app.dig("storage", "existingClaim")
        next unless claim

        resources << {
          "apiVersion" => "v1", "kind" => "PersistentVolumeClaim",
          "metadata" => { "name" => claim, "namespace" => app.fetch("namespace", "default") },
          "spec" => { "accessModes" => ["ReadWriteOnce"], "resources" => { "requests" => { "storage" => "10Gi" } } }
        }
      end
      resources.uniq
    end
  end
end
