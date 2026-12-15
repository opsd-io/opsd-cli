# frozen_string_literal: true

require "digest"
require "open3"
require "pathname"
require "tmpdir"
require "yaml"

# Exercise the published bundle in isolation. Keep these pins independent of the
# development branch and update them when the documented example is refreshed.
ROOT = Pathname(__dir__).join("../..").realpath
GUIDE = ROOT.join("docs/getting-started/quickstart.md").read
VERSION = "0.3.0"
INSTALLER_SHA = "09631a0cac99422103a0656d01e198776971ffaeb63b3f975b9918a9718c8f61"
MODULE_TAG = "v0.3.0"
MODULE_SHA = "43831065adb68e6a4464da1d7686e5fb89c974ae"

# Compare the published instructions in order. Only run the fixed commands
# below, never arbitrary shell input extracted from Markdown.
INSTALL = <<~BASH
  version=#{VERSION}
  curl -fsSL "https://raw.githubusercontent.com/opsd-io/opsd-cli/v$version/scripts/install.sh" -o install-opsd.sh &&
    sh install-opsd.sh --version "$version"
BASH
PREVIEW = <<~BASH
  export OPSD_MODULES_DIGITALOCEAN_REF=#{MODULE_TAG}
  export OPSD_WORKSPACE_ROOT="$(mktemp -d)"
  cd "$OPSD_WORKSPACE_ROOT"
  opsd config profile create work
  opsd config profile use work
  opsd config profile current
  opsd list blueprints
  opsd describe blueprint kubernetes-foundation
  opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes
  opsd validate manifest demo.yaml
  opsd render manifest demo.yaml --output live
  grep -E 'node_(count|size|auto_scale)' live/opsd.auto.tfvars
  cat live/opsd.lock.yaml
  cd "$OPSD_WORKSPACE_ROOT"
  sed 's/^      node_count: 1$/      node_count: 2/' demo.yaml > two-nodes.yaml
  opsd validate manifest two-nodes.yaml
  opsd render manifest two-nodes.yaml --output two-nodes
  diff -u live/opsd.auto.tfvars two-nodes/opsd.auto.tfvars || test "$?" -eq 1
BASH

def examples(text)
  text.scan(/^```bash\n(.*?)^```/m).flatten
end

install = ROOT.join("docs/getting-started/install.md").read
abort "Installation steps changed" unless examples(install).first == INSTALL
abort "Activation changed" unless install.include?('source "$HOME/opsd/shell/bash/init.sh"')
abort "Quickstart commands changed" unless examples(GUIDE.split("## Validate an Exit Pack").first).join == PREVIEW
readme = PREVIEW.lines.reject { |line| line.start_with?("opsd list ", "opsd describe ") }.take_while do |line|
  !line.start_with?("grep ")
end
abort "README preview changed" unless examples(ROOT.join("README.md").read).first == readme.join
abort "Wrong CLI version in guide" unless GUIDE.include?("Install CLI #{VERSION}")
abort "Wrong lock example" unless GUIDE.include?("commit starting with `#{MODULE_SHA[0, 8]}`")
abort "Wrong size example" unless GUIDE.include?('`node_size = "s-2vcpu-4gb"`')

def run(env, directory, *command, input: "")
  out, err, status = Open3.capture3(env, *command, chdir: directory.to_s, stdin_data: input, unsetenv_others: true)
  abort "#{command.join(' ')} failed (#{status.exitstatus})\n#{out}\n#{err}" unless status.success?

  out
end

def check_render(directory, workers)
  lock = YAML.safe_load_file(directory.join("opsd.lock.yaml"))
  pin = lock.fetch("provider_modules")
  abort "Wrong CLI version in lock" unless lock.dig("opsd_cli", "version") == VERSION
  abort "Unexpected module pin" unless pin.values_at("version", "commit") == [MODULE_TAG, MODULE_SHA]

  main = directory.join("main.tf").read
  %w[project vpc kubernetes].each do |name|
    abort "Missing #{name} module" unless main.include?(%Q[module "#{name}"])
  end
  vars = directory.join("opsd.auto.tfvars").read
  abort "Wrong worker count" unless vars.match?(/^node_count\s+= #{workers}$/)
  abort "Unexpected worker size" unless vars.match?(/^node_size\s+= "s-2vcpu-4gb"$/)
  abort "Expected a fixed pool" unless vars.match?(/^node_auto_scale\s+= false$/)
  vars
end

Dir.mktmpdir("opsd-quickstart-") do |dir|
  home = Pathname(dir).realpath
  env = { "HOME" => home.to_s, "TMPDIR" => home.to_s, "SHELL" => "/bin/bash",
          "PATH" => ENV.fetch("PATH"), "GIT_TERMINAL_PROMPT" => "0" }

  # Verify the tagged installer before allowing it to configure the disposable home.
  url = "https://raw.githubusercontent.com/opsd-io/opsd-cli/v#{VERSION}/scripts/install.sh"
  run(env, home, "curl", "-fsSL", url, "-o", "install-opsd.sh")
  actual = Digest::SHA256.file(home.join("install-opsd.sh")).hexdigest
  abort "Unexpected installer checksum" unless actual == INSTALLER_SHA
  run(env, home, "sh", "install-opsd.sh", "--version", VERSION)

  # macOS mktemp may choose a system directory even with TMPDIR set.
  # Keep the entire exercise inside the home removed by Dir.mktmpdir.
  preview = PREVIEW.sub("mktemp -d", 'mktemp -d "$HOME/preview.XXXXXXXX"')
  script = <<~BASH
    source "$HOME/opsd/shell/bash/init.sh"
    test "$(opsd version)" = "#{VERSION}"
    #{preview}
    pwd -P > "$HOME/workspace"
  BASH
  output = run(env, home, "bash", "-ec", script, input: "\n\n\n")
  abort "Missing work profile" unless output.include?("Current profile: work")
  workspace = Pathname(home.join("workspace").read.strip)
  abort "Unexpected workspace" unless workspace.parent == home

  spec = YAML.safe_load_file(workspace.join("demo.yaml"))
  abort "Unexpected region" unless spec.dig("metadata", "region") == "fra1"
  abort "Unexpected group" unless spec.dig("spec", "compute_groups", 0, "id") == "cluster"
  original = check_render(workspace.join("live"), 1)
  proposed = check_render(workspace.join("two-nodes"), 2)
  expected = original.sub(/^node_count\s+= 1$/) { |line| line.sub(/1$/, "2") }
  abort "Unexpected variable changes" unless proposed == expected

  puts "Quickstart passed with CLI #{VERSION} and DigitalOcean modules #{MODULE_TAG} (#{MODULE_SHA})"
end
