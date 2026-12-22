# frozen_string_literal: true

require "digest"
require "pathname"
require "yaml"

module OPSd
  # The chart ships in the synchronized Git tree. No registry or separate
  # chart release is needed, and older module revisions remain usable.
  module ApplicationChart
    PATH = "modules/applications/web-app/chart"
    OUTPUT = "layers/40-applications/workloads.yaml"

    module_function

    def pin(root)
      chart = Pathname(root).join(PATH)
      return unless chart.directory?

      metadata = YAML.safe_load_file(chart.join("Chart.yaml"))
      raise "Expected a versioned web-app chart" unless metadata["name"] == "web-app" && metadata["version"].is_a?(String) && !metadata["version"].empty?

      digest = Digest::SHA256.new
      chart.glob("**/*", File::FNM_DOTMATCH).sort.each do |file|
        raise "Unexpected symlink in web-app chart" if file.symlink?
        next unless file.file?

        digest.update(file.relative_path_from(chart).to_s).update("\0").update(Digest::SHA256.file(file).digest)
      end
      { "module" => "web-app", "chart" => "web-app", "version" => metadata.fetch("version"),
        "path" => PATH, "digest" => "sha256:#{digest.hexdigest}" }
    end

    def releases(manifest, root, locked)
      return [] unless manifest.kubernetes_component_enabled?(layer: "applications", component: "web-app")

      unless locked && locked == pin(root)
        raise "Missing or mismatched web-app chart. Run `opsd modules sync MANIFEST --update` with a revision containing the chart."
      end

      config = manifest.kubernetes_component_values(layer: "applications", component: "web-app")
      config.fetch("workloads").sort.map do |name, workload|
        values = workload.except("namespace", "gateway")
        if (profile = workload["gateway"])
          values["route"] = { "gateway" => "opsd-#{profile}-gateway", "namespace" => "default",
                              "hostname" => manifest.kubernetes_gateway_values.fetch(profile).fetch("hostname") }
        end
        [name, workload.fetch("namespace", "default"), values]
      end
    end
  end
end
