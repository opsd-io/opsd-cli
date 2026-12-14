# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"

class CliCompletionTest < Minitest::Test
  def test_installed_snapshots_match_cli_output_and_hooks_are_idempotent
    Dir.mktmpdir("opsd-completion") do |root|
      env = {
        "HOME" => root, "XDG_CACHE_HOME" => root, "OPSD_WORKSPACE_ROOT" => root,
        "OPSD_APP_ROOT" => File.expand_path("..", __dir__), "RUBY_BIN" => RbConfig.ruby
      }
      cli = File.join(env.fetch("OPSD_APP_ROOT"), "bin/opsd")
      {
        "bash" => [".local/share/bash-completion/completions/opsd", ".bashrc"],
        "zsh" => [".zsh/completions/_opsd", ".zshrc"],
        "fish" => [".config/fish/completions/opsd.fish", ".config/fish/conf.d/opsd.fish"]
      }.each do |shell, (snapshot, hook)|
        expected, err, status = Open3.capture3(env, cli, "completion", shell)
        assert status.success?, err
        assert_includes expected, "_opsd_blueprints"

        2.times do
          _, err, status = Open3.capture3(env, cli, "completion", "install", "--snapshot", shell)
          assert status.success?, err
        end
        assert_equal expected, File.read(File.join(root, snapshot))
        assert_equal 1, File.read(File.join(root, hook)).lines.count("# OPSd completion\n")
      end
    end
  end
end
