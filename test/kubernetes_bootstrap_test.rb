# frozen_string_literal: true

require "digest"
require "fileutils"
require "minitest/autorun"
require "tmpdir"
require "yaml"
require "opsd/cli"

class KubernetesBootstrapTest < Minitest::Test
  class FakeBootstrap < OPSd::KubernetesBootstrap
    Status = Struct.new(:success) do
      def success?
        success
      end
    end

    attr_reader :commands, :stdin_payloads, :stdout
    attr_accessor :active_context, :fail_secret, :fail_current_context, :fail_wait, :fail_install,
                  :failed_node_attempts

    def initialize(repository:, chart_content:, stdout: StringIO.new, stdin: StringIO.new, env: {})
      super(stdout:, stdin:, env:)
      @active_context = "demo-cluster"
      @repository = repository
      @chart_content = chart_content
      @commands = []
      @stdin_payloads = []
      @failed_node_attempts = 0
      @clock = 0
    end

    private

    def ensure_dependencies!
      nil
    end

    def capture(*command, stdin_data: nil)
      @commands << command
      @stdin_payloads << stdin_data unless stdin_data.nil?

      # Simulate a kubectl diagnostic that echoes the entire Secret.
      return [stdin_data, stdin_data, Status.new(false)] if fail_secret && command.first(2) == %w[kubectl apply]

      case command
      when ["kubectl", "config", "current-context"]
        return ["", "kubeconfig unavailable", Status.new(false)] if fail_current_context

        ["#{@active_context}\n", "", Status.new(true)]
      when ["kubectl", "get", "nodes", "--output=name", "--request-timeout=5s", "--context", "demo-cluster"]
        if failed_node_attempts.positive?
          self.failed_node_attempts -= 1
          return ["", "connection refused", Status.new(false)]
        end

        @active_context = "unrelated-cluster"
        ["node/demo\n", "", Status.new(true)]
      when ->(args) { args.first(2) == %w[kubectl wait] }
        return ["", "nodes stayed NotReady", Status.new(false)] if fail_wait

        ["", "", Status.new(true)]
      when ->(args) { args.first(2) == %w[helm upgrade] }
        return ["", "release rejected", Status.new(false)] if fail_install

        ["", "", Status.new(true)]
      else
        capture_repository_or_chart(command)
      end
    end

    def capture_repository_or_chart(command)
      if command.first == "git" && command[1] == "clone"
        destination = command.last
        FileUtils.mkdir_p(destination)
        FileUtils.cp_r(File.join(@repository, "."), destination)
        ["", "", Status.new(true)]
      elsif command.first == "helm" && command[1] == "pull"
        destination = command[command.index("--destination") + 1]
        File.write(File.join(destination, "argo-cd-10.9.6.tgz"), @chart_content)
        ["", "", Status.new(true)]
      else
        ["", "", Status.new(true)]
      end
    end

    def sleep(seconds)
      @clock += seconds
    end

    def monotonic_time
      @clock
    end
  end

  def test_missing_or_mismatched_target_stops_before_writes
    [nil, "", "other"].each do |target|
      fake = FakeBootstrap.new(repository: nil, chart_content: nil, stdin: StringIO.new("demo-cluster\n"))
      error = assert_raises(RuntimeError) { fake.run(context: target) }
      assert_includes error.message, "--context"
      assert_no_cluster_writes(fake)
    end
    fake = FakeBootstrap.new(repository: nil, chart_content: nil)
    fake.active_context = ""
    assert_raises(RuntimeError) { fake.run(context: "demo-cluster") }
    assert_no_cluster_writes(fake)
  end

  def test_helm_endpoint_override_cannot_redirect_the_installation
    fake = FakeBootstrap.new(repository: nil, chart_content: nil, env: { "HELM_KUBEAPISERVER" => "https://other.invalid" })
    error = assert_raises(RuntimeError) { fake.run(context: "demo-cluster") }
    assert_includes error.message, "HELM_KUBEAPISERVER"
    refute_includes error.message, "other.invalid"
    assert_no_cluster_writes(fake)
  end

  def test_current_context_failure_stops_before_module_or_cluster_operations
    fake = FakeBootstrap.new(repository: nil, chart_content: nil)
    fake.fail_current_context = true

    error = assert_raises(RuntimeError) { fake.run(context: "demo-cluster") }

    assert_includes error.message, "Unable to read the current Kubernetes context"
    assert_includes error.message, "kubeconfig unavailable"
    assert_equal [["kubectl", "config", "current-context"]], fake.commands
  end

  def test_retryable_node_lookup_recovers_and_keeps_the_confirmed_context
    Dir.mktmpdir do |directory|
      repository = write_module_repository(directory, chart_content: "chart")
      fake = FakeBootstrap.new(repository:, chart_content: "chart")
      fake.failed_node_attempts = 1

      fake.run(context: "demo-cluster")

      node_calls = fake.commands.select { |command| command.first(2) == %w[kubectl get] }
      assert_equal 2, node_calls.length
      assert node_calls.all? { |command| command.last == "demo-cluster" }
      assert_equal 1, fake.commands.count { |command| command.first(2) == %w[helm upgrade] }
    end
  end

  def test_not_ready_nodes_stop_before_helm_install
    Dir.mktmpdir do |directory|
      repository = write_module_repository(directory, chart_content: "chart")
      fake = FakeBootstrap.new(repository:, chart_content: "chart")
      fake.fail_wait = true

      error = assert_raises(RuntimeError) { fake.run(context: "demo-cluster") }

      assert_includes error.message, "Kubernetes nodes did not become Ready"
      assert_includes error.message, "nodes stayed NotReady"
      refute fake.commands.any? { |command| command.first(2) == %w[helm upgrade] }
    end
  end

  def test_helm_install_failure_is_reported_without_claiming_bootstrap_success
    Dir.mktmpdir do |directory|
      repository = write_module_repository(directory, chart_content: "chart")
      fake = FakeBootstrap.new(repository:, chart_content: "chart")
      fake.fail_install = true

      error = assert_raises(RuntimeError) { fake.run(context: "demo-cluster") }

      assert_includes error.message, "Argo CD installation failed"
      assert_includes error.message, "release rejected"
      refute_includes fake.stdout.string, "Argo CD is ready"
    end
  end

  def test_full_commit_ref_is_fetched_and_checked_out_detached
    Dir.mktmpdir do |directory|
      repository = write_module_repository(directory, chart_content: "chart")
      ref = "a" * 40
      fake = FakeBootstrap.new(repository:, chart_content: "chart", env: { "OPSD_MODULES_KUBERNETES_REF" => ref })

      fake.run(context: "demo-cluster")

      git_commands = fake.commands.select { |command| command.first == "git" }
      assert_equal [
        ["git", "clone", "--no-checkout", "--depth", "1", OPSd::KubernetesBootstrap::MODULES_KUBERNETES_REPOSITORY, git_commands.first.last],
        ["git", "-C", git_commands.first.last, "fetch", "--depth", "1", "origin", ref],
        ["git", "-C", git_commands.first.last, "checkout", "--detach", "FETCH_HEAD"]
      ], git_commands
    end
  end

  def test_interactive_confirmation_requires_the_exact_context
    ["", "\n", "yes\n", "other\n"].each do |answer|
      output = terminal
      fake = FakeBootstrap.new(repository: nil, chart_content: nil, stdin: terminal(answer), stdout: output)
      assert_raises(RuntimeError) { fake.run }
      assert_includes output.string, "Kubernetes context: demo-cluster"
      assert_no_cluster_writes(fake)
    end

    Dir.mktmpdir do |dir|
      repo = write_module_repository(dir, chart_content: "chart")
      fake = FakeBootstrap.new(repository: repo, chart_content: "chart", stdin: terminal("demo-cluster\n"), stdout: terminal)
      fake.run
      assert_equal 1, fake.commands.count { |cmd| cmd.first(2) == %w[helm upgrade] }
    end
  end

  def test_invalid_cli_options_are_rejected_before_launch
    [["--context", ""], ["--context"], %w[--context --manifest path],
     %w[--context one --context two], %w[--manifest file --manifest file], %w[--yes]].each do |args|
      _, error = capture_io do
        status = assert_raises(SystemExit) { OPSd::CLI.run(["bootstrap", *args]) }
        assert_equal 1, status.status
      end
      assert_includes error, "Usage: opsd bootstrap"
    end
  end

  def test_bootstraps_from_the_module_and_can_be_repeated
    Dir.mktmpdir("opsd-bootstrap-test-") do |directory|
      chart_content = "fake pinned chart archive"
      repository = write_module_repository(directory, chart_content: chart_content)
      bootstrap = FakeBootstrap.new(repository: repository, chart_content: chart_content)

      2.times do
        bootstrap.active_context = "demo-cluster"
        bootstrap.run(context: "demo-cluster")
      end

      assert_equal 2, bootstrap.commands.count { |command| command.first(2) == %w[helm upgrade] }
      install_commands = bootstrap.commands.select { |command| command.first(2) == %w[helm upgrade] }
      assert install_commands.all? { |command| command.include?("--install") }
      assert install_commands.all? { |command| command.include?("--namespace") && command[command.index("--namespace") + 1] == "argocd" }
      assert_equal 2, bootstrap.commands.count { |command| command[0..2] == %w[kubectl wait --for=condition=Ready] }
      refute bootstrap.commands.any? { |command| command[0..1] == %w[kubectl apply] }
    end
  end

  def test_creates_https_repository_secret_from_environment_without_putting_credentials_in_arguments
    Dir.mktmpdir("opsd-bootstrap-test-") do |directory|
      repository = write_module_repository(directory, chart_content: "fake pinned chart archive")
      stdout = StringIO.new
      bootstrap = FakeBootstrap.new(
        repository: repository,
        chart_content: "fake pinned chart archive",
        stdout: stdout,
        env: {
          "OPSD_ARGOCD_REPO_USERNAME" => "x-access-token",
          "OPSD_ARGOCD_REPO_PASSWORD" => "private-token-value"
        }
      )

      bootstrap.run(context: "demo-cluster", gitops_repository: { "repository_url" => "https://github.com/acme/platform.git" })

      secret_command = bootstrap.commands.find { |command| command[0..1] == %w[kubectl apply] }
      assert_equal %w[kubectl apply --namespace argocd --filename - --context demo-cluster], secret_command
      assert_equal "unrelated-cluster", bootstrap.active_context
      calls = bootstrap.commands.select do |cmd|
        (cmd.first == "kubectl" && cmd[1] != "config") || cmd.first(2) == %w[helm upgrade]
      end
      assert_equal %w[get wait upgrade apply], calls.map { |cmd| cmd[1] }
      calls.each do |cmd|
        flag = cmd.first == "helm" ? "--kube-context" : "--context"
        assert_equal 1, cmd.count(flag)
        assert_equal "demo-cluster", cmd[cmd.index(flag) + 1]
      end
      secret = YAML.safe_load(bootstrap.stdin_payloads.fetch(0))
      assert_equal "Secret", secret.fetch("kind")
      assert_equal "repository", secret.dig("metadata", "labels", "argocd.argoproj.io/secret-type")
      assert_equal "https://github.com/acme/platform.git", secret.dig("stringData", "url")
      assert_equal "x-access-token", secret.dig("stringData", "username")
      assert_equal "private-token-value", secret.dig("stringData", "password")
      refute_includes bootstrap.commands.flatten.join(" "), "private-token-value"
      refute_includes stdout.string, "private-token-value"
    end
  end

  def test_kubectl_secret_failure_keeps_credentials_out_of_diagnostics
    Dir.mktmpdir do |dir|
      output = StringIO.new
      repo = write_module_repository(dir, chart_content: "chart")
      fake = FakeBootstrap.new(repository: repo, chart_content: "chart", stdout: output,
                               env: { "OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY" => "synthetic-private-key" })
      fake.fail_secret = true
      error = assert_raises(RuntimeError) do
        fake.run(context: "demo-cluster", gitops_repository: { "repository_url" => "ssh://git@github.com/acme/platform.git" })
      end
      assert_includes error.message, "kubectl apply failed"
      refute_includes error.message, "synthetic-private-key"
      refute_includes output.string, "synthetic-private-key"
      refute_includes fake.commands.flatten.join(" "), "synthetic-private-key"
    end
  end

  def test_creates_ssh_repository_secret
    Dir.mktmpdir("opsd-bootstrap-test-") do |directory|
      repository = write_module_repository(directory, chart_content: "fake pinned chart archive")
      private_key = "-----BEGIN OPENSSH PRIVATE KEY-----\nprivate-key-value\n-----END OPENSSH PRIVATE KEY-----\n"
      bootstrap = FakeBootstrap.new(
        repository: repository,
        chart_content: "fake pinned chart archive",
        env: { "OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY" => private_key }
      )

      bootstrap.run(context: "demo-cluster", gitops_repository: { "repository_url" => "ssh://git@github.com/acme/platform.git" })

      secret = YAML.safe_load(bootstrap.stdin_payloads.fetch(0))
      assert_equal private_key, secret.dig("stringData", "sshPrivateKey")
      refute secret.dig("stringData").key?("password")
    end
  end

  def test_rejects_mismatched_repository_credentials_before_cluster_operations
    Dir.mktmpdir("opsd-bootstrap-test-") do |directory|
      repository = write_module_repository(directory, chart_content: "fake pinned chart archive")
      bootstrap = FakeBootstrap.new(
        repository: repository,
        chart_content: "fake pinned chart archive",
        env: { "OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY" => "private-key-value" }
      )

      error = assert_raises(RuntimeError) do
        bootstrap.run(context: "demo-cluster", gitops_repository: { "repository_url" => "https://github.com/acme/platform.git" })
      end

      assert_includes error.message, "requires an ssh:// repository URL"
      assert_empty bootstrap.commands
    end
  end

  def test_requires_a_gitops_manifest_when_credentials_are_configured
    Dir.mktmpdir("opsd-bootstrap-test-") do |directory|
      repository = write_module_repository(directory, chart_content: "fake pinned chart archive")
      bootstrap = FakeBootstrap.new(
        repository: repository,
        chart_content: "fake pinned chart archive",
        env: {
          "OPSD_ARGOCD_REPO_USERNAME" => "x-access-token",
          "OPSD_ARGOCD_REPO_PASSWORD" => "private-token-value"
        }
      )

      error = assert_raises(RuntimeError) { bootstrap.run(context: "demo-cluster") }

      assert_includes error.message, "Pass --manifest with a GitOps repository"
      assert_empty bootstrap.commands
    end
  end

  def test_rejects_chart_when_its_digest_does_not_match_module_metadata
    Dir.mktmpdir("opsd-bootstrap-test-") do |directory|
      repository = write_module_repository(directory, chart_content: "pinned content", digest_content: "different content")
      bootstrap = FakeBootstrap.new(repository: repository, chart_content: "pinned content")

      error = assert_raises(RuntimeError) { bootstrap.run(context: "demo-cluster") }

      assert_includes error.message, "Argo CD chart digest mismatch"
      assert_no_cluster_writes(bootstrap)
    end
  end

  def test_bootstrap_rejects_argocd_values_before_helm_or_cluster_access
    Dir.mktmpdir do |directory|
      repository = write_module_repository(directory, chart_content: "chart")
      schema = File.join(repository, "modules/bootstrap/argocd/values.schema.json")
      File.write(schema, "properties:\n  server:\n    properties:\n      service:\n        properties:\n          type: {const: ClusterIP}\n")
      data = YAML.load_file(File.expand_path("../examples/kubernetes-environment.yaml", __dir__))
      data["spec"]["layers"]["bootstrap"]["components"] = {
        "argocd" => { "enabled" => true, "values" => { "server" => { "service" => { "type" => "LoadBalancer" } } } }
      }
      bootstrap = FakeBootstrap.new(repository:, chart_content: "chart")
      error = assert_raises(RuntimeError) { bootstrap.run(context: "demo-cluster", manifest: OPSd::Manifest.new(data)) }
      assert_includes error.message, "Kubernetes module argocd: values.server.service.type"
      assert_no_cluster_writes(bootstrap)
      refute bootstrap.commands.any? { |cmd| cmd.first == "helm" }
    end
  end

  def test_bootstrap_help_is_available_without_cluster_dependencies
    stdout, = capture_io { OPSd::CLI.new(["bootstrap", "--help"]).run }

    assert_includes stdout, "Usage: opsd bootstrap [--context <name>]"
    assert_includes stdout, "Required for automation"
    assert_includes stdout, "Requires kubectl, Helm and Git"
    assert_includes stdout, "OPSD_ARGOCD_REPO_USERNAME"
    assert_includes stdout, "OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY"
  end

  def test_bootstrap_reads_gitops_repository_from_manifest
    previous_app_root = ENV["OPSD_APP_ROOT"]
    previous_workspace_root = ENV["OPSD_WORKSPACE_ROOT"]
    manifest_path = File.expand_path("../examples/kubernetes-environment.yaml", __dir__)
    manifest = OPSd::Manifest.new(YAML.load_file(manifest_path))
    captured_target = []
    bootstrap = Object.new
    bootstrap.define_singleton_method(:run) do |gitops_repository:, manifest:, context:|
      captured_target << context
      captured_target << gitops_repository
    end

    Dir.mktmpdir("opsd-bootstrap-workspace-") do |workspace|
      # The catalog recognizes a local provider by its blueprints directory.
      provider_root = File.join(workspace, "modules", "digitalocean")
      FileUtils.mkdir_p(File.join(provider_root, "blueprints"))
      metadata_path = File.join(provider_root, "opsd.yaml")
      File.write(metadata_path, YAML.dump("profiles" => { "compute" => { "kubernetes" => ["s-2vcpu-4gb"] } }))
      ENV["OPSD_APP_ROOT"] = File.expand_path("..", __dir__)
      ENV["OPSD_WORKSPACE_ROOT"] = workspace

      failure = nil
      _, stderr = capture_io do
        OPSd::KubernetesBootstrap.stub(:new, bootstrap) do
          OPSd::CLI.new(["bootstrap", "--manifest", manifest_path, "--context", "demo-cluster"]).run
        rescue SystemExit => error
          failure = error
        end
      end
      assert_nil failure, "Bootstrap CLI exited unexpectedly: #{stderr}"
    end

    assert_equal ["demo-cluster", manifest.gitops_repository], captured_target
  ensure
    ENV["OPSD_APP_ROOT"] = previous_app_root
    ENV["OPSD_WORKSPACE_ROOT"] = previous_workspace_root
  end

  private

  def assert_no_cluster_writes(bootstrap)
    assert_empty bootstrap.stdin_payloads
    unexpected = bootstrap.commands.reject do |cmd|
      cmd.first == "git" || cmd.first(2) == %w[helm pull] || cmd == %w[kubectl config current-context]
    end
    assert_empty unexpected
  end

  def terminal(text = "")
    StringIO.new(text.dup).tap { |stream| stream.define_singleton_method(:tty?) { true } }
  end

  def write_module_repository(directory, chart_content:, digest_content: chart_content)
    repository = File.join(directory, "modules-kubernetes")
    module_directory = File.join(repository, "modules", "bootstrap", "argocd")
    FileUtils.mkdir_p(module_directory)
    File.write(File.join(module_directory, "module.yaml"), module_metadata(digest_content))
    File.write(File.join(module_directory, "values.yaml"), "server:\n  service:\n    type: ClusterIP\n")
    File.write(File.join(module_directory, "values.schema.json"), "{}\n")
    repository
  end

  def module_metadata(digest_content)
    <<~YAML
      apiVersion: opsd.io/modules/v1alpha1
      kind: KubernetesModule
      metadata:
        id: argocd
        name: Argo CD
        description: Argo CD bootstrap module
      spec:
        layer: bootstrap
        source:
          type: helm
          repository: https://example.invalid/charts
          chart: argo-cd
          version: 10.9.6
          digest: sha256:#{Digest::SHA256.hexdigest(digest_content)}
        defaults: values.yaml
        schema: values.schema.json
        ownership:
          type: official
          repository: opsd-io/modules-kubernetes
        supported_providers:
          - digitalocean
        validation:
          mode: strict
    YAML
  end
end
