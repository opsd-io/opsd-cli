# frozen_string_literal: true

# Cross-repository check before the chart has a published Git revision.
# Print only workload YAML. Never change a workspace lock or contact a cluster.
require_relative "../../lib/opsd/manifest"
require_relative "../../lib/opsd/manifest_yaml"
require_relative "../../lib/opsd/platform_renderer"

abort "Usage: ruby scripts/ci/preview_applications.rb MODULES_KUBERNETES_DIR MANIFEST" unless ARGV.length == 2

root = Pathname(ARGV.first).realpath
manifest = OPSd::Manifest.new(OPSd::ManifestYaml.load_file(ARGV.last))
manifest.validate!
pin = OPSd::ApplicationChart.pin(root)
abort "Expected web-app chart under #{root}" unless pin
releases = OPSd::ApplicationChart.releases(manifest, root, pin)
abort "No web-app workloads are enabled" if releases.empty?
renderer = OPSd::PlatformRenderer.new(workspace_root: root, stdout: $stderr)
print renderer.render_workloads(root, releases)
