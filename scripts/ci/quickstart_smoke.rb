# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "pathname"
require "tmpdir"
require "yaml"

# Exercise the published bundle independently of the development checkout.
# Match the examples before running these fixed commands. Never execute Markdown.
class PublishedJourney
  ROOT = Pathname(__dir__).join("../..").realpath
  # Published assets and candidate documentation advance independently.
  VERSION = "0.3.0"
  GUIDE_VERSION = "0.4.0"
  INSTALLER_SHA = "09631a0cac99422103a0656d01e198776971ffaeb63b3f975b9918a9718c8f61"
  MODULE_TAG = "v0.3.0"
  MODULE_SHA = "43831065adb68e6a4464da1d7686e5fb89c974ae"
  KUBERNETES_SHA = "e94e9f14df0ad14528006ba17ee2af06bc778e5d"
  CONFIG_FILES = %w[main.tf variables.tf outputs.tf opsd.auto.tfvars].freeze
  SERVICES = [%w[database postgres primary-db databases], %w[cache valkey primary-cache caches]].freeze

  INSTALL = <<~BASH
    version=#{VERSION}
    curl -fsSL "https://raw.githubusercontent.com/opsd-io/opsd-cli/v$version/scripts/install.sh" -o install-opsd.sh &&
      sh install-opsd.sh --version "$version"
  BASH
  PROFILE = <<~BASH
    export OPSD_MODULES_DIGITALOCEAN_REF=#{MODULE_TAG}
    export OPSD_WORKSPACE_ROOT="$(mktemp -d)"
    cd "$OPSD_WORKSPACE_ROOT"
    opsd config profile create work
    opsd config profile use work
    opsd config profile current
  BASH
  FOUNDATION = <<~BASH
    opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes
    opsd validate manifest demo.yaml
    opsd render manifest demo.yaml --output live
  BASH
  PUBLISHED_CHANGE = "sed 's/^      node_count: 1$/      node_count: 2/' demo.yaml > two-nodes.yaml"
  GUIDE_CHANGE = <<~BASH.chomp
    cp demo.yaml two-nodes.yaml
    opsd scale compute-group two-nodes.yaml cluster --replicas 2
  BASH
  PREVIEW = <<~BASH
    #{PROFILE.chomp}
    opsd list blueprints
    opsd describe blueprint kubernetes-foundation
    #{FOUNDATION.chomp}
    grep -E 'node_(count|size|auto_scale)' live/opsd.auto.tfvars
    cat live/opsd.lock.yaml
    cd "$OPSD_WORKSPACE_ROOT"
    #{PUBLISHED_CHANGE}
    opsd validate manifest two-nodes.yaml
    opsd render manifest two-nodes.yaml --output two-nodes
    diff -u live/opsd.auto.tfvars two-nodes/opsd.auto.tfvars || test "$?" -eq 1
  BASH
  HANDOFF = <<~BASH
    cd "$OPSD_WORKSPACE_ROOT"
    opsd export exit-pack two-nodes --output handoff.tar.gz
    handoff="$(mktemp -d)"
    tar -xzf handoff.tar.gz -C "$handoff"
    (
      cd "$handoff/exit-pack" &&
      tofu init -backend=false -input=false &&
      tofu validate
    )
  BASH

  def initialize(home)
    @home = home
    @env = { "HOME" => home.to_s, "TMPDIR" => home.to_s, "SHELL" => "/bin/bash",
             "PATH" => ENV.fetch("PATH"), "GIT_TERMINAL_PROMPT" => "0" }
  end

  def run(platform: false)
    puts "CLI #{VERSION}, DigitalOcean #{MODULE_TAG} (#{MODULE_SHA})"
    check_examples
    install
    preview
    verify_policy
    check_diff
    check_lifecycle
    SERVICES.each { |service| check_service(*service) }
    handoff
    check_platform if platform
    puts "Published developer journey passed"
  rescue StandardError => e
    abort "#{@step} [CLI #{VERSION}, DigitalOcean #{MODULE_TAG} #{MODULE_SHA}]: #{e.message}"
  end

  private

  def examples(file)
    ROOT.join(file).read.scan(/^```(?:bash|sh)\n(.*?)^```/m).flatten
  end

  def compare(expected, actual)
    return if expected == actual

    left = expected.lines
    right = actual.lines
    i = (0...[left.size, right.size].max).find { |n| left[n] != right[n] }
    raise "line #{i + 1} expected #{left[i].inspect}, got #{right[i].inspect}"
  end

  def check_examples
    @step = "Installation / download"
    compare(INSTALL.sub("version=#{VERSION}", "version=#{GUIDE_VERSION}"), examples("docs/getting-started/install.md").first.to_s)
    activation = 'source "$HOME/opsd/shell/bash/init.sh"'
    raise "missing #{activation}" unless ROOT.join("docs/getting-started/install.md").read.include?(activation)

    @step = "README / local preview"
    compare(PROFILE + FOUNDATION, examples("README.md").first.to_s)
    @step = "Quickstart / comparison and Exit Pack"
    candidate = PREVIEW.sub(PUBLISHED_CHANGE, GUIDE_CHANGE)
    compare(candidate + HANDOFF, examples("docs/getting-started/quickstart.md").join)
    guide = ROOT.join("docs/getting-started/quickstart.md").read
    ["Install CLI #{GUIDE_VERSION}", "commit starting with `#{MODULE_SHA[0, 8]}`", '`node_size = "s-2vcpu-4gb"`'].each do |text|
      raise "missing #{text}" unless guide.include?(text)
    end
    @step = "Setup / profile and render"
    setup = examples("docs/getting-started/setup.md")
    compare(PROFILE + "cd \"$OPSD_WORKSPACE_ROOT\"\n" + FOUNDATION, setup[1, 2].join)
    compare("export OPSD_MODULES_KUBERNETES_REF=#{KUBERNETES_SHA}\n", setup.fetch(3).lines.first)
    @step = "Exit Pack / demo export and extraction"
    pack = examples("docs/exit-pack.md")
    compare(HANDOFF.lines.fetch(1), pack.fetch(0))
    compare(<<~BASH, pack.fetch(2))
      handoff="$(mktemp -d)"
      tar -xzf handoff.tar.gz -C "$handoff" &&
        cd "$handoff/exit-pack" &&
        tofu init -backend=false -input=false &&
        tofu validate
    BASH
    @step = "CLI reference / add and remove"
    commands = examples("docs/reference/commands.md")
    SERVICES.each do |resource, engine, id, _|
      expected = service_commands(resource, engine, id)
      compare(expected, commands.find { |block| block.start_with?("cp demo.yaml #{engine}.yaml") }.to_s)
    end
  end

  def command(*args, cwd: @workspace || @home, env: @env, input: "", status: 0)
    out, err, result = Open3.capture3(env, *args, chdir: cwd.to_s, stdin_data: input, unsetenv_others: true)
    unless result.exitstatus == status
      raise "#{args.join(' ')} returned #{result.exitstatus}, expected #{status}\n#{out}\n#{err}"
    end
    out + err
  end

  def install
    @step = "Installation / tagged installer and Bash activation"
    url = "https://raw.githubusercontent.com/opsd-io/opsd-cli/v#{VERSION}/scripts/install.sh"
    command("curl", "-fsSL", url, "-o", "install-opsd.sh")
    actual = Digest::SHA256.file(@home.join("install-opsd.sh")).hexdigest
    raise "installer checksum #{actual}" unless actual == INSTALLER_SHA

    command("sh", "install-opsd.sh", "--version", VERSION)
    @activation = 'source "$HOME/opsd/shell/bash/init.sh"'
    compare(VERSION, command("bash", "-ec", "#{@activation}\nopsd version").strip)
  end

  def check_files(path, files)
    files.each do |name|
      file = path.join(name)
      raise "#{path.basename}/#{name}: missing or empty file" unless file.file? && file.size.positive?
    end
  end

  def check_delta(before, after, expected)
    changed = CONFIG_FILES.reject { |name| FileUtils.compare_file(before.join(name), after.join(name)) }
    return if changed == expected

    raise "#{before.basename} -> #{after.basename}: expected changes in #{expected.inspect}, got #{changed.inspect}"
  end

  def check_render(path, workers)
    check_files(path, CONFIG_FILES + %w[opsd.manifest.yaml opsd.lock.yaml])
    spec = YAML.safe_load_file(path.join("opsd.manifest.yaml")).fetch("spec")
    groups = spec.fetch("compute_groups").map { |group| [group["id"], group.dig("config", "node_count")] }
    unless groups == [["cluster", workers]]
      raise "#{path.basename}/opsd.manifest.yaml: expected cluster with #{workers} workers, got #{groups.inspect}"
    end

    lock = YAML.safe_load_file(path.join("opsd.lock.yaml"))
    pin = lock.fetch("provider_modules").values_at("version", "commit")
    raise "#{path.basename} CLI #{lock['opsd_cli'].inspect}" unless lock.dig("opsd_cli", "version") == VERSION
    raise "#{path.basename} module pin #{pin.inspect}" unless pin == [MODULE_TAG, MODULE_SHA]

    main = path.join("main.tf").read
    %w[project vpc kubernetes].each do |name|
      raise "#{path.basename} missing #{name} module" unless main.include?(%Q[module "#{name}"])
    end
    vars = path.join("opsd.auto.tfvars").read
    { "node_count" => workers.to_s, "node_size" => '"s-2vcpu-4gb"', "node_auto_scale" => "false" }.each do |key, value|
      actual = vars[/^#{key}\s*= (.+)$/, 1]
      raise "#{path.basename} #{key}: expected #{value}, got #{actual.inspect}" unless actual == value
    end
    vars
  end

  def preview
    @step = "Quickstart and demo / one and two workers"
    # On macOS mktemp can ignore TMPDIR. Keep all output inside the disposable home.
    preview = PREVIEW.sub("mktemp -d", 'mktemp -d "$HOME/preview.XXXXXXXX"')
    script = <<~BASH
      #{@activation}
      #{preview}
      pwd -P > "$HOME/workspace"
      printf '%s' "$OPSD_APP_ROOT" > "$HOME/bundle"
    BASH
    output = command("bash", "-ec", script, input: "\n\n\n")
    raise "missing work profile" unless output.include?("Current profile: work")

    @workspace = Pathname(@home.join("workspace").read.strip)
    raise "unexpected workspace #{@workspace}" unless @workspace.parent == @home

    @bundle = Pathname(@home.join("bundle").read)
    @env.merge!("OPSD_APP_ROOT" => @bundle.to_s, "OPSD_WORKSPACE_ROOT" => @workspace.to_s,
                "OPSD_MODULES_DIGITALOCEAN_REF" => MODULE_TAG)
    spec = YAML.safe_load_file(@workspace.join("demo.yaml"))
    compare("fra1", spec.dig("metadata", "region").to_s)
    compare("cluster", spec.dig("spec", "compute_groups", 0, "id").to_s)
    compare(MODULE_SHA, spec.dig("spec", "origin", "modules", "commit").to_s)
    lock = YAML.safe_load_file(@workspace.join("opsd.lock.yaml"))
    compare(MODULE_SHA, lock.dig("provider_modules", "commit").to_s)
    original = check_render(@workspace.join("live"), 1)
    proposed = check_render(@workspace.join("two-nodes"), 2)
    check_delta(@workspace.join("live"), @workspace.join("two-nodes"), %w[opsd.auto.tfvars])
    compare(original.sub(/^node_count\s+= 1$/) { |line| line.sub(/1$/, "2") }, proposed)
    puts "Demo: only node_count changed (1 to 2)"
  end

  def opsd(*args, **options)
    command(@bundle.join("bin/opsd").to_s, *args, **options)
  end

  def verify_policy
    @step = "CLI reference / omitted database type"
    copy = @workspace.join("untyped.yaml")
    original = @workspace.join("demo.yaml").read
    copy.write(original)
    usage = opsd("add", "database", "untyped.yaml")
    raise "expected add help, got #{usage}" unless usage.include?("Usage: opsd add")

    compare(original, copy.read)
    @step = "CLI reference / config and plan verification"
    config = opsd("verify", "config", "demo.yaml")
    raise "starter warning missing: #{config}" unless config.include?("OPSD-SEC-002")

    # Synthetic plan changes only. Never request a provider plan or run apply.
    %w[create delete].each do |action|
      change = { address: "module.kubernetes.digitalocean_kubernetes_cluster.this", change: { actions: [action] } }
      @workspace.join("review.json").write(JSON.generate(resource_changes: [change]))
      output = opsd("verify", "plan", "review.json", status: action == "create" ? 0 : 1)
      expected = action == "create" ? "Additive changes: 1" : "OPSD-EXIT-001"
      raise "#{action} fixture: #{output}" unless output.include?(expected)
    end
  end

  def check_diff
    @step = "CLI reference / diff before OpenTofu initialization"
    compare("No changes", opsd("diff", "live", "--manifest", "demo.yaml").strip)
    opsd("diff", "missing-render", status: 2)

    @step = "CLI reference / diff after OpenTofu initialization"
    command("tofu", "init", "-backend=false", "-input=false", cwd: @workspace.join("live"))
    changes = opsd("diff", "live", "--manifest", "demo.yaml", status: 1)
    ['unmanaged ".terraform/', 'unmanaged ".terraform.lock.hcl"'].each do |prefix|
      raise "missing #{prefix}, got #{changes.lines.first(5)}" unless changes.include?(prefix)
    end
    puts "Local diff: clean before init, unmanaged OpenTofu files after init"
  end

  def check_lifecycle
    @step = "CLI reference / lifecycle snapshot"
    commands = ROOT.join("docs/reference/commands.md").read
    snapshot = JSON.parse(commands.split("### Verify policy and compatibility").last[/^```json\n(.*?)^```/m, 1])
    compare(MODULE_TAG, snapshot.fetch("provider_version"))
    compare("1.12.6", snapshot.fetch("tofu_version"))
    @workspace.join("snapshot.json").write(JSON.generate(snapshot))
    output = opsd("verify", "lifecycle", "snapshot.json", status: 1)
    ["provider module version #{MODULE_TAG}", "OpenTofu version 1.12.6"].each do |version|
      unless output.lines.any? { |line| line.include?("OPSD-LIFECYCLE-UPGRADE-MISSING") && line.include?(version) }
        raise "unexpected lifecycle result for #{version}: #{output}"
      end
    end
    puts "Lifecycle: reproduced the documented missing upgrade paths"
  end

  def service_commands(resource, engine, id)
    <<~BASH
      cp demo.yaml #{engine}.yaml
      opsd add #{resource} #{engine} #{engine}.yaml --id #{id}
      opsd validate manifest #{engine}.yaml
      opsd render manifest #{engine}.yaml --output with-#{engine}
      opsd remove #{resource} #{engine}.yaml #{id}
      opsd validate manifest #{engine}.yaml
      opsd render manifest #{engine}.yaml --output without-#{engine}
    BASH
  end

  def check_service(resource, engine, id, collection)
    @step = "DOKS catalog / add and remove #{id}"
    added = @workspace.join("with-#{engine}")
    removed = @workspace.join("without-#{engine}")
    [added, removed].each { |dir| raise "reused #{dir}" if dir.exist? }
    command("bash", "-ec", "#{@activation}\n#{service_commands(resource, engine, id)}")
    original = @workspace.join("live")
    @step = "DOKS catalog / add #{id}"
    check_render(added, 1)
    check_delta(original, added, %w[main.tf])
    check_service_manifest(added, collection, [[id, engine]])
    baseline = original.join("main.tf").read
    main = added.join("main.tf").read
    [%Q[module "#{engine}"], "module.#{engine}.urn"].each do |fragment|
      raise "live/main.tf already contains #{fragment}" if baseline.include?(fragment)
      raise "with-#{engine}/main.tf missing #{fragment}" unless main.include?(fragment)
    end

    @step = "DOKS catalog / remove #{id}"
    check_render(removed, 1)
    check_service_manifest(removed, collection, [])
    check_delta(original, removed, [])
    puts "#{engine}: module added and original configuration restored"
  end

  def check_service_manifest(path, collection, expected)
    entries = YAML.safe_load_file(path.join("opsd.manifest.yaml")).fetch("spec").fetch(collection)
    actual = entries.map { |entry| entry.values_at("id", "engine") }
    return if actual == expected

    raise "#{path.basename}/opsd.manifest.yaml: expected #{collection} #{expected.inspect}, got #{actual.inspect}"
  end

  def handoff
    @step = "Quickstart / validate an Exit Pack without OPSd"
    opsd("export", "exit-pack", "two-nodes", "--output", "handoff.tar.gz")
    handoff = @home.join("handoff")
    handoff.mkdir
    command("tar", "-xzf", "handoff.tar.gz", "-C", handoff.to_s)
    pack = handoff.join("exit-pack")
    check_render(pack, 2)
    check_files(pack, %w[HANDOFF.md README.md opsd.exit-pack.json scenario.json tofu.tfvars.example])
    project = @workspace.join("two-nodes")
    check_delta(project, pack, %w[main.tf])
    expected = project.join("main.tf").read.gsub("?ref=#{MODULE_TAG}", "?ref=#{MODULE_SHA}")
    compare(expected, pack.join("main.tf").read)
    metadata = JSON.parse(pack.join("opsd.exit-pack.json").read)
    compare(MODULE_SHA, metadata.dig("module_release", "commit").to_s)
    sources = pack.join("main.tf").read.lines.grep(/source\s*= "git::/)
    unless sources.any? && sources.all? { |line| line.include?("?ref=#{MODULE_SHA}") }
      raise "unexpected module sources: #{sources.inspect}"
    end

    # Keep only the tools needed by the recipient, even if the caller installed opsd globally.
    bin = handoff.join("bin")
    bin.mkdir
    %w[tofu git].each do |name|
      path = command("bash", "-ec", "command -v #{name}").strip
      File.symlink(path, bin.join(name))
    end
    env = { "HOME" => handoff.to_s, "PATH" => "#{bin}:/usr/bin:/bin", "GIT_TERMINAL_PROMPT" => "0" }
    command("bash", "-ec", "! command -v opsd", cwd: pack, env: env)
    command("tofu", "init", "-backend=false", "-input=false", cwd: pack, env: env)
    command("tofu", "validate", cwd: pack, env: env)
    puts "Exit Pack: two workers validated without OPSd"
  end

  def check_platform
    @step = "Setup / platform (Kubernetes modules #{KUBERNETES_SHA})"
    @env["OPSD_MODULES_KUBERNETES_REF"] = KUBERNETES_SHA
    source = @bundle.join("examples/kubernetes-environment.yaml")
    manifest = @workspace.join("platform-demo.yaml")
    manifest.write(command("sed", "s/kubernetes_version: latest/kubernetes_version: 1.33.0-do.0/", source.to_s))
    opsd("modules", "sync", manifest.basename.to_s)
    opsd("render", "manifest", manifest.basename.to_s, "--output", "platform", "--include-platform")
    lock = YAML.safe_load_file(@workspace.join("platform/opsd.lock.yaml"))
    compare(KUBERNETES_SHA, lock.dig("kubernetes_modules", "commit").to_s)
    compare(MODULE_SHA, lock.dig("provider_modules", "commit").to_s)

    argocd = @workspace.join("platform/layers/00-bootstrap/argocd")
    %w[00-bootstrap 10-infrastructure 20-monitoring 30-tools 40-applications].each do |layer|
      app = argocd.join("applications/#{layer.split('-').last}.yaml")
      compare("environments/production/layers/#{layer}", YAML.safe_load_file(app).dig("spec", "source", "path").to_s)
    end
    root = YAML.safe_load_file(argocd.join("root-application.yaml")).dig("spec", "source")
    compare("https://github.com/acme/platform.git", root.fetch("repoURL"))
    compare("main", root.fetch("targetRevision"))
    compare("environments/production/layers/00-bootstrap/argocd", root.fetch("path"))
    # CLI 0.3.0 writes Application-*.json, but kubeconform looks up application-*.json.
    # Probe the workspace filesystem instead of assuming behavior from the runner OS.
    case_sensitive = !File.identical?(@workspace.join("PLATFORM-DEMO.YAML"), manifest)
    puts "Schema cache uses a case-#{case_sensitive ? 'sensitive' : 'insensitive'} filesystem"
    basic = case_sensitive ? [57, 14] : [68, 3]
    # Sync prepares modules and charts, but the first validation must populate the provider mirrors.
    cold = opsd("validate", "manifest", "platform-demo.yaml", "--platform", "--offline", status: 1)
    unless cold.include?("Offline validation cache is missing for terraform and tofu providers")
      raise "unexpected cold-cache failure: #{cold}"
    end
    puts "Basic GitOps offline before online validation: missing provider cache as expected"
    check_coverage("platform-demo.yaml", *basic)
    check_coverage("platform-demo.yaml", *basic, offline: true)
    check_chart_schemas("platform", 68, 3)

    @step = "Setup / Gateway (Kubernetes modules #{KUBERNETES_SHA})"
    data = YAML.safe_load_file(manifest)
    spec = data.fetch("spec")
    spec.fetch("compute_groups").first.fetch("config").merge!(
      "cluster_subnet" => "10.240.0.0/16", "service_subnet" => "10.241.0.0/19"
    )
    # Load only the example's YAML data, never a shell command from documentation.
    example = ROOT.join("docs/getting-started/setup.md").read[/^```yaml\n(gateway-api:.*?)^```/m, 1]
    gateway = YAML.safe_load(example).fetch("gateway-api")
    spec.fetch("layers").fetch("infrastructure").fetch("components")["gateway-api"] = gateway
    @workspace.join("gateway-demo.yaml").write(YAML.dump(data))
    opsd("modules", "sync", "gateway-demo.yaml")
    opsd("render", "manifest", "gateway-demo.yaml", "--output", "gateway", "--include-platform")
    https = case_sensitive ? [101, 24] : [115, 10]
    check_coverage("gateway-demo.yaml", *https)
    check_chart_schemas("gateway", 115, 9, gateway: true)

    # This specific missing schema is documented for the published 0.3.0 binary.
    output = opsd("validate", "manifest", "gateway-demo.yaml", "--platform", "--offline", status: 1)
    unless output.include?("Offline validation schema is missing") && output.include?("gateway.networking.k8s.io/v1 Gateway")
      raise "unexpected offline failure: #{output}"
    end
    puts "Gateway offline: reproduced the documented missing Gateway schema on CLI #{VERSION}"
  end

  def check_coverage(file, valid, skipped, offline: false)
    args = ["validate", "manifest", file, "--platform"]
    args << "--offline" if offline
    output = opsd(*args)
    check_summary(args.join(" "), output, valid, skipped)
  end

  # Recheck the rendered files with lowercase schema names outside the CLI cache.
  # Only the CRD definitions and the unbundled Gateway may be skipped here.
  def check_chart_schemas(directory, valid, definitions, gateway: false)
    cache = @workspace.join(".opsd/cache/kubeconform")
    schemas = @home.join("#{directory}-schemas")
    schemas.mkdir
    cache.join("crds").glob("*.json").each do |path|
      File.symlink(path, schemas.join(path.basename.to_s.downcase))
    end
    rendered = @workspace.join(directory)
    files = rendered.glob("layers/**/*.yaml") + rendered.glob("platform/**/*.yaml")
    output = command("kubeconform", "-strict", "-ignore-missing-schemas", "-summary", "-verbose",
                     "-kubernetes-version", "1.33.0",
                     "-schema-location", "file://#{cache}/builtin/v1.33.0-standalone-strict/{{.ResourceKind}}{{.KindSuffix}}.json",
                     "-schema-location", "file://#{schemas}/{{.ResourceKind}}-{{.Group}}-{{.ResourceAPIVersion}}.json",
                     *files.map(&:to_s))
    expected = { "CustomResourceDefinition" => definitions }
    expected["Gateway"] = 1 if gateway
    skipped = output.scan(/(\S+) skipped$/).flatten.tally
    raise "#{directory} expected skips #{expected}, got #{skipped}" unless skipped == expected

    check_summary("#{directory} with chart schemas", output, valid, expected.values.sum)
  end

  def check_summary(label, output, valid, skipped)
    expected = "Valid: #{valid}, Invalid: 0, Errors: 0, Skipped: #{skipped}"
    summary = output.lines.find { |line| line.start_with?("Summary:") }&.strip
    raise "#{label} expected #{expected}, got #{summary || output}" unless summary&.end_with?(" - #{expected}")

    puts "#{label}: #{expected}"
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby scripts/ci/quickstart_smoke.rb [--platform]" unless ARGV.empty? || ARGV == ["--platform"]

  Dir.mktmpdir("opsd-quickstart-") do |dir|
    PublishedJourney.new(Pathname(dir).realpath).run(platform: ARGV.include?("--platform"))
  end
end
