# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

class SetupCheckTest < Minitest::Test
  SOURCE = File.expand_path("..", __dir__)
  CHECK = "scripts/ci/check_setup.rb"
  PREPARE = "scripts/ci/prepare_runner_python.sh"
  RUNNER = "scripts/ci/run_mcp_real_tools_tests.sh"
  BUILDER = "scripts/release/build_portable_bundle.sh"
  MARKER = "synthetic-sensitive-value"

  def setup
    @root = Dir.mktmpdir("opsd setup ")
    @bin = File.join(@root, "bin")
    %w[bin home scripts/ci scripts/release test/mcp].each { |dir| FileUtils.mkdir_p(File.join(@root, dir)) }
    [CHECK, PREPARE, RUNNER, BUILDER, ".ruby-version"].each { |file| FileUtils.cp(File.join(SOURCE, file), File.join(@root, file)) }
    write("test/mcp/pyproject.toml", "requires-python = \">=3.10,<3.11\"\n")
    write(".tool-versions", "opentofu 2.0.0\nterraform 1.0.0\nhelm 3.0.0\nkubeconform 0.6.1\n")
    tool("fixture-ruby", %("#{RbConfig.ruby}" -I"#{@root}" "$@"))
    interpreter = File.join(@bin, "fixture-ruby")
    @env = { "HOME" => File.join(@root, "home"), "PATH" => @bin, "SECRET" => MARKER,
             "RUBY_BIN" => interpreter, "OPSD_RUBY_BIN" => interpreter }
    File.symlink("/bin/bash", File.join(@bin, "bash"))
    File.symlink("/bin/sh", File.join(@bin, "sh"))
    File.symlink("/usr/bin/dirname", File.join(@bin, "dirname"))
    tool("git", 'echo "git version 2.0.0"')
    write("openssl.rb", 'module OpenSSL; OPENSSL_VERSION = "fixture"; end')
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_default_unit_suite_needs_no_python_openssl_or_platform_tools
    broken_openssl
    output = check_setup
    assert_includes output, "OK    Minitest"
    refute_match(/OpenSSL|uv|Python|terraform|helm|tofu|kubeconform/, output)
    File.unlink(File.join(@bin, "git"))
    assert_includes check_setup("unit", status: 1), "Install Git"
  end

  def test_only_actions_prepares_python_and_only_in_runner_temp
    tool("uv", 'echo "$*"')
    @env.merge!("RUNNER_TEMP" => @root, "UV_PYTHON_INSTALL_DIR" => File.join(@root, "managed"), "UV_PYTHON" => "3.11.12")
    command = ["/bin/sh", File.join(@root, PREPARE)]
    assert_empty run_process(*command).first
    @env["GITHUB_ACTIONS"] = "true"
    assert_equal "python install --no-bin 3.11.12", run_process(*command).first.strip
    @env["UV_PYTHON_INSTALL_DIR"] = "/outside-runner"
    assert_empty run_process(*command).first
  end

  def test_mcp_uses_uv_offline_and_the_project_python_range
    assert_includes check_setup("mcp", status: 1), "Install uv"
    python_tools
    assert_includes check_setup("mcp"), "Python >=3.10,<3.11"
    tool("python", 'echo "3.11.0"')
    assert_includes check_setup("mcp", status: 1), "FAIL  Python"
    File.unlink(File.join(@bin, "python"))
    assert_includes check_setup("mcp", status: 1), "FAIL  Python"
  end

  def test_platform_and_package_use_distinct_requirements
    platform_tools
    assert_includes check_setup("platform"), "OK    Ruby OpenSSL"
    assert_includes check_setup("package", status: 1), "FAIL  tar"
    %w[tar otool install_name_tool codesign readelf ldd].each { |name| tool(name, "exit 1") }
    assert_includes check_setup("package"), "OK    tar"
    assert_empty Dir.children(@env.fetch("HOME"))
  end

  def test_wrong_versions_missing_tools_and_untrusted_output
    platform_tools
    write(".ruby-version", "0.0.1")
    write(".tool-versions", File.read(File.join(@root, ".tool-versions")).sub("2.0.0", "2.0.1"))
    tool("terraform", 'echo "$SECRET"; echo "$SECRET" >&2; exit 1')
    tool("helm", 'echo "v3.0.0-rc.1"')
    File.unlink(File.join(@bin, "kubeconform"))
    output = check_setup("platform", status: 1)
    ["MRI Ruby 0.0.1", "terraform 1.0.0", "tofu 2.0.1. Found 2.0.0", "helm 3.0.0", "kubeconform 0.6.1"].each do |text|
      assert_includes output, "FAIL  #{text}"
    end
  end

  def test_failed_openssl_check_stops_real_runner_and_build_before_side_effects
    platform_tools
    broken_openssl
    %w[tar otool install_name_tool codesign readelf ldd].each { |name| tool(name, "exit 1") }
    [RUNNER, BUILDER].each do |script|
      out, err, result = run_process("/bin/sh", File.join(@root, script))
      assert_equal 1, result.exitstatus
      assert_empty out
      assert_includes err, "FAIL  Ruby OpenSSL"
      refute File.exist?(File.join(@root, "dist"))
      refute File.exist?(File.join(@root, "unexpected-uv"))
    end
  end

  def test_source_server_cannot_depend_on_shell_only_library_paths
    python_tools
    @env["RUBYLIB"] = @root
    write("yaml.rb", 'raise LoadError, "missing" unless ENV["RUBYLIB"]')
    assert_includes check_setup("mcp", status: 1), "FAIL  Ruby JSON and YAML"
  end

  def test_ruby_override_is_checked_and_diagnostics_do_not_echo_it
    python_tools
    @env["RUBY_BIN"] = File.join(@root, MARKER)
    assert_includes check_setup("mcp", status: 1), "FAIL  MRI Ruby"
  end

  def test_invalid_settings_are_not_echoed
    write(".ruby-version", MARKER)
    assert_includes check_setup("unit", status: 1), "repository version settings"
  end

  def test_help_and_invalid_arguments_do_not_probe_tools
    assert_includes check_setup("--help"), "Usage:"
    assert_includes check_setup(MARKER, status: 2), "Usage:"
    assert_includes check_setup("unit", "platform", status: 2), "Usage:"
  end

  private

  def run_process(*command)
    out, err, result = Open3.capture3(@env, *command, chdir: @root, unsetenv_others: true)
    refute_includes out + err, MARKER
    [out, err, result]
  end

  def check_setup(*args, status: 0)
    out, err, result = run_process(RbConfig.ruby, File.join(@root, CHECK), *args)
    assert_equal status, result.exitstatus, out + err
    out + err
  end

  def broken_openssl
    write("openssl.rb", "raise LoadError, '#{MARKER}'")
  end

  def python_tools
    tool("uv", <<~'SH')
      case "$*" in
        --version) echo 'uv 0.13.1' ;;
        "python find --offline --no-python-downloads --no-cache --project "*">=3.10,<3.11")
          echo "$PATH/python" ;;
        *) : > unexpected-uv; exit 7 ;;
      esac
    SH
    tool("python", 'echo "3.10.8"')
  end

  def platform_tools
    python_tools
    { "terraform" => "1.0.0", "tofu" => "2.0.0" }.each do |name, version|
      tool(name, <<~SH)
        [ "$CHECKPOINT_DISABLE" = 1 ] && [ "$*" = "version -json" ] || exit 1
        echo '{"terraform_version":"#{version}"}'
      SH
    end
    tool("helm", 'echo "v3.0.0+build"')
    tool("kubeconform", 'echo "v0.6.1"')
  end

  def write(path, content)
    File.write(File.join(@root, path), content)
  end

  def tool(name, script)
    write("bin/#{name}", "#!/bin/sh\n#{script}\n")
    File.chmod(0o755, File.join(@bin, name))
  end
end
