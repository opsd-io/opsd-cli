# frozen_string_literal: true

module OPSd
  class CLI
    module Completion
      private

      def run_completion
        shell = @argv.shift

        case shell
        when nil, "--help", "-h"
          puts completion_usage
        when "install"
          run_completion_install
        else
          puts ShellCompletion.new.script(shell)
        end
      end

      def run_completion_install
        args = @argv.dup
        return puts(completion_install_usage) if args.empty? || args.any? { |value| help_flag?(value) }

        snapshot = args.delete("--snapshot")
        unknown_option = args.find { |value| value.start_with?("-") }
        raise "Unknown completion install option: #{unknown_option}" if unknown_option

        shell = args.shift
        return puts(completion_install_usage) if shell.nil?
        raise "Usage: opsd completion install [--snapshot] <bash|zsh|fish>" if args.any?

        warm_completion_cache
        script, destination = completion_install_payload(shell, snapshot: snapshot)
        destination.dirname.mkpath
        destination.write(script)
        hook_path = completion_hook_path(shell)
        append_block(path: hook_path, text: completion_install_hook(shell, destination))

        puts "Installed #{shell} completion #{snapshot ? 'snapshot' : 'loader'}."
        puts "Touched: #{display_path(destination)}, #{display_path(hook_path)}"
        puts "Run now: source #{display_path(hook_path)} to activate shell completion."
      end

      def completion_install_payload(shell, snapshot:)
        home = Pathname(ENV.fetch("HOME"))
        launcher = Shellwords.escape(completion_launcher_path.to_s)

        destination = case shell
                      when "bash" then home.join(".local/share/bash-completion/completions/opsd")
                      when "zsh" then home.join(".zsh/completions/_opsd")
                      when "fish" then home.join(".config/fish/completions/opsd.fish")
                      else raise "Unsupported completion shell: #{shell}"
                      end
        script = if snapshot
                   ShellCompletion.new.script(shell)
                 elsif shell == "fish"
                   "#{launcher} completion fish | source\n"
                 else
                   %Q(eval "$(#{launcher} completion #{shell})"\n)
                 end
        [script, destination]
      end

      def completion_launcher_path
        @app_root.join("bin/opsd")
      end

      def warm_completion_cache
        cache_root = Pathname(ENV.fetch("XDG_CACHE_HOME", File.join(ENV.fetch("HOME"), ".cache")))
        cache_dir = cache_root.join("opsd")
        cache_dir.mkpath

        write_cache_file(cache_dir.join("profiles.txt"), completion_profile_names)
      rescue StandardError => e
        warn "Completion cache warmup failed: #{e.message}"
      end

      def completion_profile_names
        stdout, status = Open3.capture2e(completion_launcher_path.to_s, "config", "profile", "list")
        return [] unless status.success?

        stdout.each_line.filter_map do |line|
          match = line.match(/^\s{2}([^\s]+)/)
          match&.[](1)
        end
      rescue StandardError
        []
      end

      def write_cache_file(path, entries)
        path.dirname.mkpath
        path.write(Array(entries).join("\n").concat(entries.empty? ? "" : "\n"))
      end

      def completion_hook_path(shell)
        home = Pathname(ENV.fetch("HOME"))

        case shell
        when "bash"
          home.join(".bashrc")
        when "zsh"
          home.join(".zshrc")
        when "fish"
          home.join(".config/fish/conf.d/opsd.fish")
        else
          raise "Unsupported completion shell: #{shell}"
        end
      end

      def completion_install_hook(shell, destination)
        case shell
        when "bash"
          <<~BASH
            # OPSd completion
            if [ -r #{destination.to_s.inspect} ]; then
              . #{destination.to_s.inspect}
            fi
            # OPSd completion end
          BASH
        when "zsh"
          <<~ZSH
            # OPSd completion
            if ! whence compdef >/dev/null 2>&1; then
              autoload -Uz compinit
              compinit
            fi
            if [ -r #{destination.to_s.inspect} ]; then
              . #{destination.to_s.inspect}
              compdef _opsd opsd
            fi
            # OPSd completion end
          ZSH
        when "fish"
          <<~FISH
            # OPSd completion
            if test -r #{destination.to_s.inspect}
                source #{destination.to_s.inspect}
            end
            # OPSd completion end
          FISH
        else
          raise "Unsupported completion shell: #{shell}"
        end
      end

      def append_block(path:, text:)
        existing = path.exist? ? path.read : ""
        return if existing.include?(text)

        path.dirname.mkpath
        File.open(path, "a") do |file|
          file.write("\n") if !existing.empty? && !existing.end_with?("\n")
          file.write(text)
          file.write("\n") unless text.end_with?("\n")
        end
      end
    end
  end
end
