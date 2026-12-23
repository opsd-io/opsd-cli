# frozen_string_literal: true

require_relative "commands"

module OPSd
  class ShellCompletion
    def script(shell)
      case shell
      when "bash" then bash_completion_script
      when "zsh" then zsh_completion_script
      when "fish" then fish_completion_script
      else raise "Unsupported completion shell: #{shell}"
      end
    end

    private

    COMPLETION_COMMANDS = Commands::ROOTS
    FILE_COMMANDS = %w[validate render modules export diff bootstrap].freeze
    COMPLETION_VALUES = {
      completion: %w[install bash zsh fish],
      config: %w[profile],
      config_profile: %w[list show create edit use current remove-token],
      list: Commands.subjects("list"),
      describe: Commands.subjects("describe"),
      init: %w[blueprint application],
      modules: Commands.subjects("modules"),
      verify: Commands.subjects("verify"),
      export: Commands.subjects("export"),
      add: %w[compute-group database cache object-storage cdn-endpoint load-balancer node],
      resize: %w[compute-group cache database],
      scale: %w[compute-group],
      attach_detach: %w[compute-group],
      remove: %w[compute-group database cache object-storage load-balancer cdn-endpoint node],
      add_database: %w[postgres mysql],
      add_cache: %w[valkey],
      add_node: %w[vm],
      resize_options: Commands.flags("resize compute-group"),
      scale_options: Commands.flags("scale compute-group"),
      attach_options: Commands.flags("attach compute-group"),
      detach_options: Commands.flags("detach compute-group")
    }.freeze

    def completion_values(key)
      return COMPLETION_COMMANDS.join(" ") if key == :commands

      COMPLETION_VALUES.fetch(key).join(" ")
    end

    def file_command_cases
      FILE_COMMANDS.map do |root|
        subjects = Commands.subjects(root)
        path = [root, subjects.first].compact.join(" ")
        "#{root}) subjects='#{subjects.join(' ')}' flags='#{Commands.flags(path).join(' ')}' ;;"
      end.join("\n")
    end

    def file_command_subjects
      (FILE_COMMANDS - %w[diff bootstrap]).map do |root|
        "#{root}) _values 'subject' #{Commands.subjects(root).join(' ')} ;;"
      end.join("\n")
    end

    def file_command_flags
      Commands::DEFINITIONS.filter_map do |path, args|
        next unless FILE_COMMANDS.include?(path.split.first) && args.any?(&:first)

        "\"#{path}\") compadd -- #{Commands.flags(path).join(' ')} ;;"
      end.join("\n")
    end

    def file_fish_lines(command)
      FILE_COMMANDS.flat_map do |root|
        prefix = "complete -c #{command} -n '__fish_seen_subcommand_from #{root}'"
        subjects = Commands.subjects(root)
        lines = [subjects.empty? ? "#{prefix} -F" : "#{prefix} -a '#{subjects.join(' ')}'"]
        paths = subjects.empty? ? [root] : subjects.map { |name| "#{root} #{name}" }
        paths.each do |path|
          condition = path.split.map { |word| "__fish_seen_subcommand_from #{word}" }.join("; and ")
          Commands::DEFINITIONS.fetch(path).each do |flag, arg|
            next unless flag

            value = arg["type"] == "boolean" ? "" : " -r -F"
            value = " -r -f" if flag == "--context"
            lines << "complete -c #{command} -n '#{condition}' -l #{flag.delete_prefix('--')}#{value}"
          end
        end
        lines
      end.join("\n")
    end

    def completion_command_targets
      ["opsd", "bin/opsd"]
    end

    def bash_completion_script
      targets = completion_command_targets.join(" ")

      <<~BASH
        #{completion_blueprint_helpers(:bash)}
        _opsd_manifest_files() {
          local candidate
          local -a files=()

          shopt -s nullglob
          for candidate in *.yaml *.yml; do
            [[ -f "$candidate" ]] || continue
            files+=("$candidate")
          done
          shopt -u nullglob

          printf '%s\n' "${files[@]}"
        }

        _opsd_manifest_exact() {
          local current="${1:-}"
          local previous="${2:-}"
          local candidate
          local manifest
          local -a manifests=()

          while IFS= read -r manifest; do
            [[ -n "$manifest" ]] || continue
            manifests+=("$manifest")
          done < <(_opsd_manifest_files)
          for candidate in "$current" "$previous"; do
            [[ -n "$candidate" ]] || continue
            for manifest in "${manifests[@]}"; do
              [[ "$manifest" == "$candidate" ]] && return 0
            done
          done

          return 1
        }

        _opsd() {
          local cur prev words cword
          if declare -F _init_completion >/dev/null 2>&1; then
            _init_completion || return
          else
            cur="${COMP_WORDS[COMP_CWORD]}"
            prev="${COMP_WORDS[COMP_CWORD-1]}"
            words=("${COMP_WORDS[@]}")
            cword="${COMP_CWORD}"
          fi

          local command_name="${words[1]-}"
          command_name="${command_name##*/}"
        local commands="#{completion_values(:commands)}"

          case "${command_name}" in
            completion)
              COMPREPLY=( $(compgen -W "#{completion_values(:completion)}" -- "$cur") )
              ;;
            config)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:config)}" -- "$cur") )
              elif [[ $cword -eq 4 && ${words[2]-} == profile && ${words[3]-} == create ]]; then
                if [[ -z "$cur" ]]; then
                  COMPREPLY=( $(compgen -W "profile-name" -- "$cur") )
                fi
              elif [[ $cword -eq 4 && ${words[2]-} == profile && ${words[3]-} =~ ^(show|edit|use|remove-token)$ ]]; then
                COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_profiles))" -- "$cur") )
              elif [[ $cword -eq 3 && ${words[2]-} == profile ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:config_profile)}" -- "$cur") )
              fi
              ;;
            #{FILE_COMMANDS.join("|")})
              local subjects="" flags=""
              case "$command_name" in
                #{file_command_cases}
              esac
              if [[ $command_name == bootstrap && "$prev" != --manifest ]]; then
                COMPREPLY=()
                if [[ "$prev" != --context ]]; then COMPREPLY=( $(compgen -W "$flags" -- "$cur") ); fi
              elif [[ "$prev" == --output || "$prev" == --manifest || ( $command_name == diff && $cword -eq 2 ) ]]; then
                local kind=file
                if [[ $command_name == render || ( $command_name == diff && $prev != --manifest ) ]]; then kind=directory; fi
                COMPREPLY=()
                while IFS= read -r item; do COMPREPLY+=("$item"); done < <(compgen -A "$kind" -- "$cur")
              elif [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "$subjects" -- "$cur") )
              elif [[ $cword -eq 3 && $command_name != diff ]]; then
                COMPREPLY=()
                while IFS= read -r item; do COMPREPLY+=("$item"); done < <(compgen -f -- "$cur")
              elif [[ $command_name != validate || ${words[2]-} != module ]]; then
                COMPREPLY=( $(compgen -W "$flags" -- "$cur") )
              fi
              ;;
            verify)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:verify)}" -- "$cur") )
              elif [[ ${words[2]-} == config && $cword -ge 3 ]]; then
                if _opsd_manifest_exact "$cur" "${words[cword-1]-}"; then
                  COMPREPLY=()
                else
                  COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_manifest_files))" -- "$cur") )
                fi
              elif [[ ${words[2]-} == plan && $cword -ge 3 ]]; then
                if _opsd_manifest_exact "$cur" "${words[cword-1]-}"; then
                  COMPREPLY=()
                else
                  COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_manifest_files))" -- "$cur") )
                fi
              elif [[ ${words[2]-} == lifecycle && $cword -ge 3 ]]; then
                if _opsd_manifest_exact "$cur" "${words[cword-1]-}"; then
                  COMPREPLY=()
                else
                  COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_manifest_files))" -- "$cur") )
                fi
              fi
              ;;
            add)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:add)}" -- "$cur") )
              elif [[ ${words[2]-} == database && $cword -eq 3 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:add_database)}" -- "$cur") )
              elif [[ ${words[2]-} == cache && $cword -eq 3 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:add_cache)}" -- "$cur") )
              elif [[ ${words[2]-} == node && $cword -eq 3 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:add_node)}" -- "$cur") )
              fi
              ;;
            resize)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:resize)}" -- "$cur") )
              else
                COMPREPLY=( $(compgen -W "#{completion_values(:resize_options)}" -- "$cur") )
              fi
              ;;
            scale)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:scale)}" -- "$cur") )
              else
                COMPREPLY=( $(compgen -W "#{completion_values(:scale_options)}" -- "$cur") )
              fi
              ;;
            attach)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:attach_detach)}" -- "$cur") )
              else
                COMPREPLY=( $(compgen -W "#{completion_values(:attach_options)}" -- "$cur") )
              fi
              ;;
            detach)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:attach_detach)}" -- "$cur") )
              else
                COMPREPLY=( $(compgen -W "#{completion_values(:detach_options)}" -- "$cur") )
              fi
              ;;
            remove)
              if [[ $cword -eq 2 ]]; then
                COMPREPLY=( $(compgen -W "#{completion_values(:remove)}" -- "$cur") )
              fi
              ;;
            #{completion_blueprint_case_blocks(:bash)}
            *)
              COMPREPLY=( $(compgen -W "$commands" -- "$cur") )
              ;;
          esac
        }

        complete -F _opsd #{targets}
      BASH
    end

    def zsh_completion_script
      targets = completion_command_targets.join(" ")

      <<~ZSH
        #compdef opsd

        #{completion_blueprint_helpers(:zsh)}
        _opsd_manifest_files() {
          local candidate
          local -a files=()

          setopt local_options null_glob
          for candidate in *.yaml *.yml; do
            [[ -f "$candidate" ]] || continue
            files+=("$candidate")
          done

          printf '%s\n' "${files[@]}"
        }

        _opsd_manifest_exact() {
          local current="$1"
          local previous="$2"
          local candidate
          local -a manifests

          manifests=("${(@f)$(_opsd_manifest_files)}")
          for candidate in "$current" "$previous"; do
            [[ -n "$candidate" ]] || continue
            for manifest in "${manifests[@]}"; do
              [[ "$manifest" == "$candidate" ]] && return 0
            done
          done

          return 1
        }

        _opsd() {
          local context state line
          typeset -A opt_args

          _arguments -C \
          '1:command:(#{completion_values(:commands)})' \
            '2:subcommand:->subcommand' \
            '3:argument:->argument' \
            '*::args:->args'

          local command_name="${line[1]##*/}"

          case $state in
            subcommand)
              case $command_name in
                completion) _values 'completion command' #{completion_values(:completion)} ;;
                config) _values 'config command' #{completion_values(:config)} ;;
                list) _values 'list topic' blueprints ;;
                describe) _values 'describe subject' blueprint ;;
                init) _values 'init subject' #{completion_values(:init)} ;;
                #{file_command_subjects}
                diff) _files -/ ;;
                bootstrap) compadd -- #{Commands.flags("bootstrap").join(" ")} ;;
                verify) _values 'verify target' #{completion_values(:verify)} ;;

                add) _values 'add target' #{completion_values(:add)} ;;
                resize) _values 'resize target' #{completion_values(:resize)} ;;
                scale) _values 'scale target' #{completion_values(:scale)} ;;
                attach|detach) _values 'attach target' #{completion_values(:attach_detach)} ;;
                remove) _values 'remove target' #{completion_values(:remove)} ;;
              esac
              ;;
            argument|args)
              case "$line[1] $line[2]" in
                "config profile")
                  if [[ "$line[3]" == "create" ]]; then
                    if [[ -z "$line[4]" ]]; then
                      compadd -d 'Type a new profile name; replace profile-name with your own value.' -- profile-name
                    fi
                  elif [[ -n "$line[3]" && "$line[3]" =~ ^(show|edit|use|remove-token)$ ]]; then
                    _message 'Type an existing profile name.'
                    compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_profiles))
                  elif (( CURRENT == 4 )); then
                    _values 'profile command' #{completion_values(:config_profile)}
                  fi
                  ;;
                "config profile use"|"config profile edit"|"config profile show"|"config profile remove-token")
                  if (( CURRENT == 4 )); then
                    compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_profiles))
                  fi
                  ;;
                "bootstrap "*)
                  case "$words[CURRENT-1]" in
                    --manifest) _files ;;
                    --context) _message 'Expected Kubernetes context' ;;
                    *) compadd -- #{Commands.flags("bootstrap").join(" ")} ;;
                  esac
                  ;;
                "diff "*)
                  if [[ "$words[CURRENT-1]" == --manifest ]]; then _files; else compadd -- #{Commands.flags("diff").join(" ")}; fi
                  ;;
                "validate manifest"|"validate module"|"render manifest"|"modules sync"|"export exit-pack")
                  if [[ "$words[CURRENT-1]" == --output && "$line[1]" == render ]]; then
                    _files -/
                  elif (( CURRENT == 4 )) || [[ "$words[CURRENT-1]" == --output ]]; then
                    _files
                  else
                    case "$line[1] $line[2]" in
                      #{file_command_flags}
                    esac
                  fi
                  ;;
                "verify config")
                  if (( CURRENT >= 4 )) && ! _opsd_manifest_exact "$line[CURRENT]" "$line[CURRENT-1]"; then
                    compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_manifest_files))
                  fi
                  ;;
                "verify plan")
                  if (( CURRENT >= 4 )) && ! _opsd_manifest_exact "$line[CURRENT]" "$line[CURRENT-1]"; then
                    compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_manifest_files))
                  fi
                  ;;
                "verify lifecycle")
                  if (( CURRENT >= 4 )) && ! _opsd_manifest_exact "$line[CURRENT]" "$line[CURRENT-1]"; then
                    compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_manifest_files))
                  fi
                  ;;
                "add database")
                  if (( CURRENT == 4 )); then
                    _values 'engine' #{completion_values(:add_database)}
                  fi
                  ;;
                "add cache")
                  if (( CURRENT == 4 )); then
                    _values 'engine' #{completion_values(:add_cache)}
                  fi
                  ;;
                "add node")
                  if (( CURRENT == 4 )); then
                    _values 'type' #{completion_values(:add_node)}
                  fi
                  ;;
                "resize compute-group"|"resize cache"|"resize database")
                  _values 'option' #{completion_values(:resize_options)}
                  ;;
                "scale compute-group")
                  _values 'option' #{completion_values(:scale_options)}
                  ;;
                "attach compute-group")
                  _values 'option' #{completion_values(:attach_options)}
                  ;;
                "detach compute-group")
                  _values 'option' #{completion_values(:detach_options)}
                  ;;
                "init application")
                  if (( CURRENT == 4 )); then
                    _values 'pattern' internal public managed-database stateful
                  elif (( CURRENT == 6 )) && [[ "$words[4]" == stateful ]]; then
                    _values 'option' --managed-database
                  fi
                  ;;
                #{completion_blueprint_case_blocks(:zsh)}
              esac
              ;;
          esac
        }

        compdef _opsd #{targets}
      ZSH
    end

    def fish_completion_script
      targets = completion_command_targets

      <<~FISH
        #{targets.map { |command| fish_completion_block(command) }.join("\n\n")}
      FISH
    end

    def fish_completion_block(command)
      <<~FISH.chomp
        function _opsd_manifest_files
            set -l candidate
            set -l files

            for candidate in *.yaml *.yml
                test -f "$candidate"; or continue
                set files $files $candidate
            end

            printf '%s\n' $files
        end

        function _opsd_manifest_exact
            set -l current (commandline -ct)
            set -l previous
            set -l tokens (commandline -opc)
            set -l files (_opsd_manifest_files)

            if test (count $tokens) -gt 0
                set previous $tokens[-1]
            end

            for candidate in $current $previous
                if test -n "$candidate"
                    for manifest in $files
                        if test "$manifest" = "$candidate"
                            return 0
                        end
                    end
                end
            end

            return 1
        end

        function _opsd_manifest_suggestions
            set -l current (commandline -ct)
            set -l files (_opsd_manifest_files)
            set -l previous
            set -l tokens (commandline -opc)

            if test (count $tokens) -gt 0
                set previous $tokens[-1]
            end

            if _opsd_manifest_exact
                return 0
            end

            for candidate in $files
                if test "$candidate" != "$current" -a "$candidate" != "$previous"
                    printf '%s\n' "$candidate"
                end
            end
        end

        function _opsd_profiles
            set -l current (commandline -ct)
            set -l cache_root "$XDG_CACHE_HOME"
            if test -z "$cache_root"
                set cache_root "$HOME/.cache"
            end

            set -l cache_file "$cache_root/opsd/profiles.txt"
            if set -q __opsd_profiles_cache[1]
                for profile in $__opsd_profiles_cache
                    if test "$profile" != "$current"
                        printf '%s\n' "$profile"
                    end
                end
                return
            end

            if test -s "$cache_file"
                set -g __opsd_profiles_cache (cat "$cache_file")
                for profile in $__opsd_profiles_cache
                    if test "$profile" != "$current"
                        printf '%s\n' "$profile"
                    end
                end
                return
            end

            return 1
        end

        function _opsd_blueprints
            set -l workspace_root $OPSD_WORKSPACE_ROOT
            if test -z "$workspace_root"
                set workspace_root (pwd)
            end

            for blueprint_file in $workspace_root/modules/*/blueprints/*.yaml $workspace_root/.opsd/cache/releases/*/*/modules/*/blueprints/*.yaml
                test -f "$blueprint_file"; or continue

                set -l blueprint_id (awk -F': *' '/^id:/{print $2; exit}' "$blueprint_file")
                if test -z "$blueprint_id"
                    set blueprint_id (basename "$blueprint_file" .yaml)
                end

                printf '%s\n' $blueprint_id
            end
        end

        function _opsd_variants
            set -l blueprint $argv[1]
            test -n "$blueprint"; or return 1

            set -l workspace_root $OPSD_WORKSPACE_ROOT
            if test -z "$workspace_root"
                set workspace_root (pwd)
            end

            for blueprint_file in $workspace_root/modules/*/blueprints/$blueprint.yaml $workspace_root/.opsd/cache/releases/*/*/modules/*/blueprints/$blueprint.yaml
                test -f "$blueprint_file"; or continue

                awk '
                    /^variants:/ { in_variants = 1; next }
                    in_variants && /^[^[:space:]]/ { exit }
                    in_variants && /^  - id:/ { print $3 }
                ' "$blueprint_file"
                return 0
            end

            return 1
        end

        function _opsd_variant_exact
            set -l blueprint $argv[1]
            if test -z "$blueprint"
                set -l tokens (commandline -opc)
                if test (count $tokens) -ge 3
                    set blueprint $tokens[3]
                end
            end

            set -l current (commandline -ct)
            set -l previous
            set -l tokens (commandline -opc)
            set -l variants (_opsd_variants $blueprint)

            if test (count $tokens) -gt 0
                set previous $tokens[-1]
            end

            for candidate in $current $previous
                test -n "$candidate"; or continue
                for variant in $variants
                    if test "$variant" = "$candidate"
                        return 0
                    end
                end
            end

            return 1
        end

        function _opsd_blueprint_exact
            set -l current (commandline -ct)
            set -l previous
            set -l tokens (commandline -opc)
            set -l blueprints (_opsd_blueprints)

            if test (count $tokens) -gt 0
                set previous $tokens[-1]
            end

            for candidate in $current $previous
                test -n "$candidate"; or continue
                for blueprint in $blueprints
                    if test "$blueprint" = "$candidate"
                        return 0
                    end
                end
            end

            return 1
        end

        function _opsd_variant_requested
            for token in (commandline -opc)
                if test "$token" = "--variant"
                    return 0
                end
            end

            return 1
        end

        complete -c #{command} -n '__fish_seen_subcommand_from init' -a 'application'
        complete -c #{command} -n '__fish_seen_subcommand_from init; and __fish_seen_subcommand_from application; and test (count (commandline -opc)) -eq 3' -a 'internal public managed-database stateful'
        complete -c #{command} -n '__fish_seen_subcommand_from init; and __fish_seen_subcommand_from application; and __fish_seen_subcommand_from stateful' -l managed-database
        #{completion_blueprint_fish_lines(command)}

        complete -c #{command} -f
        complete -c #{command} -n '__fish_use_subcommand' -a '#{completion_values(:commands)}'

        complete -c #{command} -n '__fish_seen_subcommand_from completion' -a '#{completion_values(:completion)}'
        complete -c #{command} -n '__fish_seen_subcommand_from config' -a '#{completion_values(:config)}'
        complete -c #{command} -n '__fish_seen_subcommand_from config; and __fish_seen_subcommand_from profile; and not __fish_seen_subcommand_from list show create edit use current remove-token' -a '#{completion_values(:config_profile)}'
        complete -c #{command} -n '__fish_seen_subcommand_from config; and __fish_seen_subcommand_from profile; and __fish_seen_subcommand_from create' -a 'profile-name' -d 'Type a new profile name; replace profile-name with your own value.'
        complete -c #{command} -n '__fish_seen_subcommand_from config; and __fish_seen_subcommand_from profile; and __fish_seen_subcommand_from use' -a '(_opsd_profiles)' -d 'Type an existing profile name to activate it.'
        complete -c #{command} -n '__fish_seen_subcommand_from config; and __fish_seen_subcommand_from profile; and __fish_seen_subcommand_from edit' -a '(_opsd_profiles)' -d 'Type an existing profile name to edit it.'
        complete -c #{command} -n '__fish_seen_subcommand_from config; and __fish_seen_subcommand_from profile; and __fish_seen_subcommand_from show' -a '(_opsd_profiles)' -d 'Type an existing profile name to inspect it.'
        #{completion_blueprint_fish_lines(command)}
        #{file_fish_lines(command)}
        complete -c #{command} -n '__fish_seen_subcommand_from verify' -a '#{completion_values(:verify)}'
        complete -c #{command} -n '__fish_seen_subcommand_from validate; and __fish_seen_subcommand_from manifest' -a '(_opsd_manifest_suggestions)'
        complete -c #{command} -n '__fish_seen_subcommand_from verify; and __fish_seen_subcommand_from config' -a '(_opsd_manifest_suggestions)'
        complete -c #{command} -n '__fish_seen_subcommand_from verify; and __fish_seen_subcommand_from plan' -a '(_opsd_manifest_suggestions)'
        complete -c #{command} -n '__fish_seen_subcommand_from verify; and __fish_seen_subcommand_from lifecycle' -a '(_opsd_manifest_suggestions)'
        complete -c #{command} -n '__fish_seen_subcommand_from render; and __fish_seen_subcommand_from manifest' -a '(_opsd_manifest_suggestions)'
        complete -c #{command} -n '__fish_seen_subcommand_from add' -a '#{completion_values(:add)}'
        complete -c #{command} -n '__fish_seen_subcommand_from resize' -a '#{completion_values(:resize)}'
        complete -c #{command} -n '__fish_seen_subcommand_from scale' -a '#{completion_values(:scale)}'
        complete -c #{command} -n '__fish_seen_subcommand_from attach detach' -a '#{completion_values(:attach_detach)}'
        complete -c #{command} -n '__fish_seen_subcommand_from remove' -a '#{completion_values(:remove)}'

        complete -c #{command} -n '__fish_seen_subcommand_from add database' -a '#{completion_values(:add_database)}'
        complete -c #{command} -n '__fish_seen_subcommand_from add cache' -a '#{completion_values(:add_cache)}'
        complete -c #{command} -n '__fish_seen_subcommand_from add node' -a '#{completion_values(:add_node)}'
        complete -c #{command} -n '__fish_seen_subcommand_from config profile; and __fish_seen_subcommand_from show edit use remove-token' -a '(_opsd_profiles)' -d 'Type an existing profile name.'
        complete -c #{command} -n '__fish_seen_subcommand_from resize compute-group resize cache resize database' -l #{completion_values(:resize_options).delete_prefix("--")}
        complete -c #{command} -n '__fish_seen_subcommand_from scale compute-group' -l #{completion_values(:scale_options).delete_prefix("--")}
        complete -c #{command} -n '__fish_seen_subcommand_from attach compute-group' -l #{completion_values(:attach_options).delete_prefix("--")}
        complete -c #{command} -n '__fish_seen_subcommand_from detach compute-group' -l #{completion_values(:detach_options).delete_prefix("--")}
      FISH
    end

    def completion_blueprint_helpers(shell)
      case shell
      when :bash
        <<~BASH
          _opsd_blueprints() {
            local workspace_root="${OPSD_WORKSPACE_ROOT:-$PWD}"
            local blueprint_file
            local blueprint_id

            shopt -s nullglob
            for blueprint_file in \
              "$workspace_root"/modules/*/blueprints/*.yaml \
              "$workspace_root"/.opsd/cache/releases/*/*/modules/*/blueprints/*.yaml; do
              blueprint_id="$(awk -F': *' '/^id:/{print $2; exit}' "$blueprint_file")"
              [[ -n "$blueprint_id" ]] || blueprint_id="${blueprint_file##*/}"
              printf '%s\n' "${blueprint_id%.yaml}"
            done
            shopt -u nullglob
          }

          _opsd_blueprint_exact() {
            local current="${1:-}"
            local previous="${2:-}"
            local candidate
            local blueprint
            local -a blueprints=()

            while IFS= read -r blueprint; do
              [[ -n "$blueprint" ]] || continue
              blueprints+=("$blueprint")
            done < <(_opsd_blueprints)
            for candidate in "$current" "$previous"; do
              [[ -n "$candidate" ]] || continue
              for blueprint in "${blueprints[@]}"; do
                [[ "$blueprint" == "$candidate" ]] && return 0
              done
            done

            return 1
          }

          _opsd_without_current() {
            local current="${1:-}"
            shift || true
            local candidate
            for candidate in "$@"; do
              [[ -n "$candidate" ]] || continue
              [[ "$candidate" == "$current" ]] && continue
              printf '%s\n' "$candidate"
            done
          }

          _opsd_variant_exact() {
            local blueprint="${1:-}"
            local current="${2:-}"
            local previous="${3:-}"
            local candidate
            local variant
            local -a variants=()

            while IFS= read -r variant; do
              [[ -n "$variant" ]] || continue
              variants+=("$variant")
            done < <(_opsd_variants "$blueprint")

            for candidate in "$current" "$previous"; do
              [[ -n "$candidate" ]] || continue
              for variant in "${variants[@]}"; do
                [[ "$variant" == "$candidate" ]] && return 0
              done
            done

            return 1
          }

          _opsd_variant_requested() {
            local token
            for token in "${words[@]}"; do
              [[ "$token" == "--variant" || "$token" == "--wizard" ]] && return 0
            done

            return 1
          }

          _opsd_profiles() {
            local cache_file
            cache_file="${XDG_CACHE_HOME:-$HOME/.cache}/opsd/profiles.txt"
            local profile

            if declare -p _OPSD_PROFILES_CACHE >/dev/null 2>&1 && (( ${#_OPSD_PROFILES_CACHE[@]} )); then
              printf '%s\n' "${_OPSD_PROFILES_CACHE[@]}"
              return
            fi

            if [[ -s "$cache_file" ]]; then
              _OPSD_PROFILES_CACHE=()
              while IFS= read -r profile; do
                [[ -n "$profile" ]] || continue
                _OPSD_PROFILES_CACHE+=("$profile")
              done < "$cache_file"
              printf '%s\n' "${_OPSD_PROFILES_CACHE[@]}"
              return
            fi

            return 1
          }

          _opsd_variants() {
            local blueprint="${1:-}"
            local workspace_root="${OPSD_WORKSPACE_ROOT:-$PWD}"
            local blueprint_file

            [[ -n "$blueprint" ]] || return 1

            shopt -s nullglob
            for blueprint_file in \
              "$workspace_root"/modules/*/blueprints/"$blueprint".yaml \
              "$workspace_root"/.opsd/cache/releases/*/*/modules/*/blueprints/"$blueprint".yaml; do
              awk '
                /^variants:/ { in_variants = 1; next }
                in_variants && /^[^[:space:]]/ { exit }
                in_variants && /^  - id:/ { print $3 }
              ' "$blueprint_file"
              shopt -u nullglob
              return 0
            done
            shopt -u nullglob

            return 1
          }
        BASH
      when :zsh
        <<~ZSH
          _opsd_blueprints() {
            local workspace_root="${OPSD_WORKSPACE_ROOT:-$PWD}"
            local blueprint_file
            local blueprint_id

            setopt local_options null_glob
            for blueprint_file in "$workspace_root"/modules/*/blueprints/*.yaml "$workspace_root"/.opsd/cache/releases/*/*/modules/*/blueprints/*.yaml; do
              blueprint_id="$(awk -F': *' '/^id:/{print $2; exit}' "$blueprint_file")"
              [[ -n "$blueprint_id" ]] || blueprint_id="${blueprint_file:t:r}"
              print -r -- "${blueprint_id%.yaml}"
            done
          }

          _opsd_blueprint_exact() {
            local current="$1"
            local previous="$2"
            local candidate
            local -a blueprints

            blueprints=("${(@f)$(_opsd_blueprints)}")
            for candidate in "$current" "$previous"; do
              [[ -n "$candidate" ]] || continue
              for blueprint in "${blueprints[@]}"; do
                [[ "$blueprint" == "$candidate" ]] && return 0
              done
            done

            return 1
          }

          _opsd_without_current() {
            local current="$1"
            shift || true
            local candidate
            local -a filtered=()

            for candidate in "$@"; do
              [[ -n "$candidate" ]] || continue
              [[ "$candidate" == "$current" ]] && continue
              filtered+=("$candidate")
            done

            printf '%s\n' "${filtered[@]}"
          }

          _opsd_variant_exact() {
            local blueprint="$1"
            local current="$2"
            local previous="$3"
            local candidate
            local variant
            local -a variants
            variants=("${(@f)$(_opsd_variants "$blueprint")}")

            for candidate in "$current" "$previous"; do
              [[ -n "$candidate" ]] || continue
              for variant in "${variants[@]}"; do
                [[ "$variant" == "$candidate" ]] && return 0
              done
            done

            return 1
          }

          _opsd_variant_requested() {
            local token
            for token in "${line[@]}"; do
              [[ "$token" == --variant || "$token" == --wizard ]] && return 0
            done

            return 1
          }

          _opsd_profiles() {
            local cache_file
            cache_file="${XDG_CACHE_HOME:-$HOME/.cache}/opsd/profiles.txt"

            if [[ -n "${_OPSD_PROFILES_CACHE+set}" && ${#_OPSD_PROFILES_CACHE[@]} -gt 0 ]]; then
              printf '%s\n' "${_OPSD_PROFILES_CACHE[@]}"
              return
            fi

            if [[ -s "$cache_file" ]]; then
              typeset -ga _OPSD_PROFILES_CACHE
              _OPSD_PROFILES_CACHE=("${(@f)$(cat "$cache_file")}")
              printf '%s\n' "${_OPSD_PROFILES_CACHE[@]}"
              return
            fi

            return 1
          }

          _opsd_variants() {
            local blueprint="$1"
            local workspace_root="${OPSD_WORKSPACE_ROOT:-$PWD}"
            local blueprint_file

            [[ -n "$blueprint" ]] || return 1

            setopt local_options null_glob
            for blueprint_file in "$workspace_root"/modules/*/blueprints/"$blueprint".yaml "$workspace_root"/.opsd/cache/releases/*/*/modules/*/blueprints/"$blueprint".yaml; do
              awk '
                /^variants:/ { in_variants = 1; next }
                in_variants && /^[^[:space:]]/ { exit }
                in_variants && /^  - id:/ { print $3 }
              ' "$blueprint_file"
              return 0
            done

            return 1
          }
        ZSH
      else
        raise "Unsupported completion shell: #{shell}"
      end
    end

    def completion_blueprint_subject_branch(shell, command_name)
      case shell
      when :bash
        <<~BASH
          #{command_name})
            if [[ $cword -eq 2 ]]; then
              COMPREPLY=( $(compgen -W "#{command_name == 'init' ? completion_values(:init) : 'blueprint'}" -- "$cur") )
            elif [[ ${words[1]-} == init && ${words[2]-} == application ]]; then
              if [[ $cword -eq 3 ]]; then
                COMPREPLY=( $(compgen -W "internal public managed-database stateful" -- "$cur") )
              elif [[ $cword -eq 5 && ${words[3]-} == stateful ]]; then
                COMPREPLY=( $(compgen -W "--managed-database" -- "$cur") )
              fi
            elif [[ ${words[2]-} == blueprint && $cword -ge 3 ]]; then
              if _opsd_variant_requested; then
                if _opsd_variant_exact "${words[3]-}" "$cur" "${words[cword-1]-}"; then
                  COMPREPLY=()
                else
                  COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_variants "${words[3]-}"))" -- "$cur") )
                fi
              elif _opsd_blueprint_exact "$cur" "${words[cword-1]-}"; then
                COMPREPLY=( $(compgen -W "--variant --wizard" -- "$cur") )
              else
                COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_blueprints))" -- "$cur") )
              fi
            elif [[ ${prev} == --variant ]]; then
              if _opsd_variant_exact "${words[3]-}" "$cur" "${words[cword-1]-}"; then
                COMPREPLY=()
              else
                COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_variants "${words[3]-}"))" -- "$cur") )
              fi
            else
              COMPREPLY=( $(compgen -W "--variant --wizard" -- "$cur") )
            fi
            ;;
        BASH
      when :zsh
        <<~ZSH
          "#{command_name} blueprint")
            if _opsd_variant_requested; then
              if _opsd_variant_exact "$line[3]" "$line[CURRENT]" "$line[CURRENT-1]"; then
                return 0
              fi
              compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_variants "$line[3]"))
            elif (( CURRENT >= 4 )) && _opsd_blueprint_exact "$line[3]" "$line[4]"; then
              _values 'option' --variant --wizard
            elif (( CURRENT >= 4 )); then
              compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_blueprints))
            elif [[ "$words[CURRENT-1]" == "--variant" ]]; then
              if _opsd_variant_exact "$line[3]" "$line[CURRENT]" "$line[CURRENT-1]"; then
                return 0
              fi
              compadd -- $(_opsd_without_current "$line[CURRENT]" $(_opsd_variants "$line[3]"))
            else
              _values 'option' --variant --wizard
            fi
            ;;
        ZSH
      else
        raise "Unsupported completion shell: #{shell}"
      end
    end

    def completion_blueprint_case_blocks(shell)
      completion_blueprint_completion_rules.map do |entry|
        case entry.fetch(:type)
        when :list
          completion_blueprint_list_branch(shell)
        when :subject
          completion_blueprint_subject_branch(shell, entry.fetch(:command))
        else
          raise "Unsupported blueprint completion type: #{entry.inspect}"
        end
      end.join("\n")
    end

    def completion_blueprint_fish_lines(command)
      completion_blueprint_completion_rules.flat_map do |entry|
        case entry.fetch(:type)
        when :list
          [
            "complete -c #{command} -n '__fish_seen_subcommand_from list' -a 'blueprints'",
            "complete -c #{command} -n '__fish_seen_subcommand_from list; and __fish_seen_subcommand_from blueprints; and test (count (commandline -opc)) -eq 3' -a '(_opsd_blueprints)'"
          ]
        when :subject
          subject = entry.fetch(:subject)
          [
            "complete -c #{command} -n '__fish_seen_subcommand_from #{entry.fetch(:command)}' -a '#{subject}'",
            "complete -c #{command} -n '__fish_seen_subcommand_from #{entry.fetch(:command)}; and __fish_seen_subcommand_from #{subject}; and not _opsd_variant_requested; and not _opsd_blueprint_exact' -a '(_opsd_blueprints)'",
            "complete -c #{command} -n '__fish_seen_subcommand_from #{entry.fetch(:command)}; and __fish_seen_subcommand_from #{subject}; and not _opsd_variant_requested; and _opsd_blueprint_exact; and not _opsd_variant_exact' -a '--variant --wizard'",
            "complete -c #{command} -n '__fish_seen_subcommand_from #{entry.fetch(:command)}; and __fish_seen_subcommand_from #{subject}; and _opsd_variant_requested; and not _opsd_variant_exact' -a '(_opsd_variants)'"
          ]
        else
          raise "Unsupported blueprint completion type: #{entry.inspect}"
        end
      end.join("\n")
    end

    def completion_blueprint_completion_rules
      [
        { type: :list, command: "list", subject: "blueprints" },
        { type: :subject, command: "describe", subject: "blueprint" },
        { type: :subject, command: "init", subject: "blueprint" }
      ]
    end

    def completion_blueprint_list_branch(shell)
      case shell
      when :bash
        <<~BASH
          list)
            if [[ $cword -eq 2 ]]; then
              COMPREPLY=( $(compgen -W "blueprints" -- "$cur") )
            elif [[ ${words[2]-} == blueprints && $cword -eq 3 ]]; then
              for candidate in "${words[@]:3}"; do
                [[ -n "$candidate" ]] || continue
                if _opsd_blueprint_exact "$candidate" ""; then
                  COMPREPLY=()
                  return
                fi
              done
              COMPREPLY=( $(compgen -W "$(_opsd_without_current "$cur" $(_opsd_blueprints))" -- "$cur") )
            fi
            ;;
        BASH
      when :zsh
        <<~ZSH
          "list blueprints")
            if _opsd_blueprint_exact "$words[CURRENT]" "$words[CURRENT-1]"; then
              return 0
            fi

            if (( CURRENT >= 4 )); then
              compadd -- $(_opsd_without_current "$words[CURRENT]" $(_opsd_blueprints))
            fi
            return 0
            ;;
        ZSH
      else
        raise "Unsupported completion shell: #{shell}"
      end
    end
  end
end
