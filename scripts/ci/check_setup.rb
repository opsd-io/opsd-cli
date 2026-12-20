# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

# Source checkout only. Probe versions without running a project or installing tools.
class SetupCheck
  ROOT = File.expand_path("../..", __dir__)
  VERSION = /\A\d+\.\d+\.\d+\z/
  SUITES = %w[unit mcp platform package].freeze
  USAGE = "Usage: ruby scripts/ci/check_setup.rb [unit|mcp|platform|package] (default: unit)"
  PROBE_ENV = {
    "CHECKPOINT_DISABLE" => "1", "TF_LOG" => nil, "TF_LOG_PATH" => nil,
    "TF_CLI_ARGS" => nil, "TF_CLI_ARGS_version" => nil,
    "UV_OFFLINE" => "1", "UV_PYTHON_DOWNLOADS" => "never", "GIT_TERMINAL_PROMPT" => "0"
  }.freeze

  def initialize(suite)
    @suite = suite
    @errors = 0
    override = ENV["OPSD_RUBY_BIN"] if suite == "package"
    override = ENV["RUBY_BIN"] if %w[mcp platform].include?(suite)
    @ruby = override.to_s.empty? ? RbConfig.ruby : override
  end

  def run
    check_ruby
    check("Git", probe("git", "--version")&.start_with?("git version "), "Install Git and put it on PATH.")
    if @suite == "unit"
      check_path("bash")
      check("Minitest", probe(@ruby, "-rminitest", "-e", "exit 0"), "Make minitest available to the selected Ruby.")
    else
      check_python
      check_platform if %w[platform package].include?(@suite)
      check_packaging if @suite == "package"
    end
    @errors.zero? ? 0 : 1
  rescue SystemCallError, KeyError, ArgumentError
    warn "Invalid or missing repository version settings. Restore the files from the checkout."
    1
  end

  private

  # Never forward tool output or exception details. They may include local
  # configuration, credentials or paths. Use the checkout for version-manager shims.
  def probe(executable, *args, isolated: false)
    env = isolated ? ENV.to_h.slice("HOME", "PATH", "RUBY_BIN") : PROBE_ENV
    output, _, status = Open3.capture3(env, [executable, executable], *args, chdir: ROOT, unsetenv_others: isolated)
    output.strip if status.success? && output.valid_encoding?
  rescue SystemCallError
    nil
  end

  def check(label, passed, remedy)
    if passed
      puts "OK    #{label}"
    else
      @errors += 1
      warn "FAIL  #{label}. #{remedy}"
    end
    passed
  end

  def check_version(tool, expected, actual, remedy)
    # A numeric version is safe to show. Discard paths, banners and error text.
    raise ArgumentError unless VERSION.match?(expected)

    found = VERSION.match?(actual.to_s) ? "Found #{actual}." : "Missing or unreadable version."
    check("#{tool} #{expected}", actual == expected, "#{found} #{remedy}")
  end

  def check_path(tool)
    present = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |dir|
      path = File.join(dir, tool)
      File.file?(path) && File.executable?(path)
    end
    check(tool, present, "Install #{tool} and put it on PATH.")
  end

  def check_ruby
    version = File.read(File.join(ROOT, ".ruby-version")).strip
    actual = probe(@ruby, "--disable-gems", "-e", 'print RUBY_ENGINE, " ", RUBY_VERSION')
    mri = actual.to_s[/\Aruby (\d+\.\d+\.\d+)\z/, 1]
    return unless check_version("MRI Ruby", version, mri, "Select MRI from .ruby-version and check your Ruby override.")
    return if @suite == "unit"

    # Match server_environment in test/mcp/mcp_protocol_test.py. The packaged
    # launcher restores its own library paths from runtime/environment.sh.
    isolated = @suite != "package" && !ENV["OPSD_MCP_TEST_APP_ROOT"]
    libraries = probe(@ruby, "--disable-gems", "-rjson", "-ryaml", "-e", "exit 0", isolated: isolated)
    check("Ruby JSON and YAML", libraries, "Use a Ruby that can load its libraries without shell-only paths.")
    return if @suite == "mcp"

    loaded = probe(@ruby, "--disable-gems", "-ropenssl", "-e", "print OpenSSL::OPENSSL_VERSION", isolated: isolated)
    check("Ruby OpenSSL", !loaded.to_s.empty?, "Repair the OpenSSL libraries or rebuild the selected Ruby with OpenSSL support.")
  end

  def check_python
    require "rubygems"
    project = File.join(ROOT, "test/mcp")
    spec = File.read(File.join(project, "pyproject.toml"))[/^requires-python\s*=\s*"([^"]+)"/, 1]
    raise ArgumentError unless spec&.match?(/\A[<>=~!0-9., ]+\z/)

    required = Gem::Requirement.new(*spec.split(","))
    uv = probe("uv", "--version").to_s[/\Auv (\d+\.\d+\.\d+)\b/, 1]
    return unless check(["uv", uv].compact.join(" "), uv, "Install uv and put it on PATH.")

    python = probe("uv", "python", "find", "--offline", "--no-python-downloads", "--no-cache", "--project", project, spec)
    if python&.start_with?("/")
      version = probe(python, "-I", "-B", "-S", "-c", "import sys; print('.'.join(map(str, sys.version_info[:3])))")
    end
    compatible = VERSION.match?(version) && required.satisfied_by?(Gem::Version.new(version))
    check("Python #{spec}", compatible, "Check uv python find and the interpreter required by test/mcp/pyproject.toml.")
  end

  def check_platform
    versions = File.readlines(File.join(ROOT, ".tool-versions")).filter_map do |line|
      tool, version = line.split("#", 2).first.to_s.split
      [tool, version] if version
    end.to_h
    %w[terraform opentofu helm kubeconform].each do |name|
      expected = versions.fetch(name)
      tool = name == "opentofu" ? "tofu" : name
      actual = case tool
               when "helm" then probe(tool, "version", "--short")&.split("+")&.first&.delete_prefix("v")
               when "kubeconform" then probe(tool, "-v")&.delete_prefix("v")
               else infrastructure_version(tool)
               end
      check_version(tool, expected, actual, "Select #{name} from .tool-versions and check PATH.")
    end
  end

  def infrastructure_version(tool)
    data = JSON.parse(probe(tool, "version", "-json").to_s)
    data["terraform_version"] if data.is_a?(Hash)
  rescue JSON::ParserError
    nil
  end

  def check_packaging
    check_path("tar")
    case RUBY_PLATFORM
    when /darwin/ then %w[otool install_name_tool codesign].each { |tool| check_path(tool) }
    when /linux/ then %w[ldd readelf].each { |tool| check_path(tool) }
    else check("Bundle platform", false, "Build on macOS or Linux.")
    end
  end
end

if $PROGRAM_NAME == __FILE__
  if ARGV == ["--help"] || ARGV == ["-h"]
    puts SetupCheck::USAGE
    exit 0
  end
  suite = ARGV.first || "unit"
  unless ARGV.size <= 1 && SetupCheck::SUITES.include?(suite)
    warn SetupCheck::USAGE
    exit 2
  end
  exit SetupCheck.new(suite).run
end
