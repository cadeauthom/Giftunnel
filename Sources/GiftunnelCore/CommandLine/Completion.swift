import Foundation

/// Completion scripts of `giftunnel completion zsh|bash`; command lists from `CommandTable`.
extension ControlOutput {
    /// zsh completion: `eval "$(giftunnel completion zsh)"` in a file zsh reads at startup
    /// (~/.zshrc or a file it sources), after compinit.
    /// Profile names come from `giftunnel __profiles`, hosts from `giftunnel __hosts`.
    static let zshCompletion = #"""
        _giftunnel() {
          local -a hostopts setopts
          hostopts=(--config-file --no-config-file --when-network --any-network --timeout --at --remove)
          setopts=(--name --port --auto-restart --no-auto-restart --auto-connect --no-auto-connect
                   --interactive --no-interactive)
          if (( CURRENT == 2 )); then
            local ret=1
            \#(CommandTable.zshCommandGroups)
            return ret
          fi
          case $words[2] in
            export)
              if (( CURRENT == 3 )); then compadd -- ${(f)"$(giftunnel __profiles 2>/dev/null)"}
              elif [[ $words[CURRENT-1] == --to ]]; then _files
              else compadd -- --to --force; fi ;;
            import)
              if (( CURRENT == 3 )); then
                compadd -- ${${(f)"$(print -l ~/.config/giftunnel/profiles/*.json(N:t))"}%.json}; _files -g '*.json'
              else compadd -- --name; fi ;;
            stop|dismiss|port|env)
              (( CURRENT == 3 )) && compadd -- ${(f)"$(giftunnel __profiles 2>/dev/null)"} ;;
            restart|show|wait)
              local -A opts; opts=(restart '--no-wait --dialog' show --json wait --timeout)
              if (( CURRENT == 3 )); then compadd -- ${(f)"$(giftunnel __profiles 2>/dev/null)"}
              elif [[ $words[CURRENT-1] != --timeout ]]; then compadd -- ${=opts[$words[2]]}; fi ;;
            start)
              if (( CURRENT == 3 )); then compadd -- ${(f)"$(giftunnel __profiles 2>/dev/null)"}
              else compadd -- --force --no-wait --dialog; fi ;;
            status)
              if (( CURRENT == 3 )); then compadd -- --json --active --names --port --state ${(f)"$(giftunnel __profiles 2>/dev/null)"}
              else compadd -- --json --active --names --port --state; fi ;;
            new) compadd -- $setopts ;;
            update)
              if (( CURRENT == 3 )); then compadd -- ${(f)"$(giftunnel __profiles 2>/dev/null)"}
              elif (( CURRENT == 4 )); then compadd -- host --delete --at $setopts
              elif [[ $words[4] == host ]]; then
                if (( CURRENT == 5 )); then compadd -- ${(f)"$(giftunnel __hosts 2>/dev/null)"}
                elif [[ $words[CURRENT-1] == --when-network ]]; then compadd -- ${(f)"$(giftunnel __networks 2>/dev/null)"}
                elif [[ $words[CURRENT-1] == --config-file ]]; then _files
                else compadd -- $hostopts; fi
              else compadd -- --at $setopts; fi ;;
            networks)
              if (( CURRENT == 3 )); then compadd -- --json add-current add rename use-current forget
              elif (( CURRENT == 4 )); then
                case $words[3] in
                  rename|use-current|forget) compadd -- ${(f)"$(giftunnel __networks 2>/dev/null)"} ;;
                  add-current) compadd -- --router ;;
                esac
              else
                case $words[3] in
                  add-current) compadd -- --router ;;
                  use-current) compadd -- --any-router ;;
                  add) (( ${words[(I)--ssid]} )) || compadd -- --ssid ;;
                  forget) compadd -- --yes ;;
                esac
              fi ;;
            auto) (( CURRENT == 3 )) && compadd on off || compadd -- --no-wait ;;
            log)
              if [[ $words[CURRENT-1] == --profile ]]; then compadd -- ${(f)"$(giftunnel __profiles 2>/dev/null)"}
              else compadd -- -f --follow --profile; fi ;;
            save)
              if [[ $words[CURRENT-1] == --network ]]; then compadd -- ${(f)"$(giftunnel __networks 2>/dev/null)"}
              else compadd -- --overwrite --network ${(f)"$(giftunnel __profiles 2>/dev/null)"}; fi ;;
            reload)
              if (( CURRENT == 3 )); then compadd profiles general
              elif [[ $words[3] == profiles && $words[CURRENT-1] == --network ]]; then
                compadd -- ${(f)"$(giftunnel __networks 2>/dev/null)"}
              elif [[ $words[3] == profiles ]]; then compadd -- --network ${(f)"$(giftunnel __profiles 2>/dev/null)"}; fi ;;
            config)
              if (( CURRENT == 3 )); then compadd -- \#(GeneralSettings.keys.joined(separator: " "))
              elif (( CURRENT == 4 )); then
                case $words[3] in
                  cutOn.sleepLongerThanMinutes) compadd never ;;
                  cutOn.*|notifications.*) compadd on off ;;
                  toggleAutoConnectShortcut) compadd none ;;
                  logs.directory|defaults.sshPath) _files ;;
                esac
              fi ;;
            launch-at-login) (( CURRENT == 3 )) && compadd on off ;;
            duplicate)
              if (( CURRENT == 3 )); then compadd -- ${(f)"$(giftunnel __profiles 2>/dev/null)"}
              else compadd -- --name; fi ;;
            completion) compadd zsh bash ;;
          esac
        }
        compdef _giftunnel giftunnel
        """#
    /// bash completion (bash 3.2, the one of macOS, or later): `eval "$(giftunnel
    /// completion bash)"` in ~/.bash_profile. Same sources as the zsh one.
    static let bashCompletion = #"""
        _giftunnel_lines() {  # candidates, one per line (network names may hold spaces)
          local IFS=$'\n'
          COMPREPLY+=( $(compgen -W "$1" -- "$cur") )
        }
        _giftunnel_words() { _giftunnel_lines "$(printf '%s\n' "$@")"; }
        _giftunnel_profiles() { _giftunnel_lines "$(giftunnel __profiles 2>/dev/null)"; }
        _giftunnel_networks() { _giftunnel_lines "$(giftunnel __networks 2>/dev/null)"; }
        _giftunnel_files() {  # files and folders; $1: only the files matching this pattern
          local IFS=$'\n'
          if [ -z "$1" ]; then COMPREPLY+=( $(compgen -f -- "$cur") ); return; fi
          COMPREPLY+=( $(compgen -d -- "$cur") $(compgen -f -X "!$1" -- "$cur") )
        }
        _giftunnel() {
          local cur=${COMP_WORDS[COMP_CWORD]} prev=${COMP_WORDS[COMP_CWORD-1]}
          local n=$COMP_CWORD cmd=${COMP_WORDS[1]} sub=${COMP_WORDS[2]}
          local setopts='--name --port --auto-restart --no-auto-restart --auto-connect --no-auto-connect --interactive --no-interactive'
          COMPREPLY=()
          if [ "$n" -eq 1 ]; then
            _giftunnel_words \#(CommandTable.bashCommands)
            return
          fi
          case $cmd in
            stop|dismiss|port|env)
              [ "$n" -eq 2 ] && _giftunnel_profiles ;;
            restart|show|wait)
              if [ "$n" -eq 2 ]; then _giftunnel_profiles
              elif [ "$prev" != --timeout ]; then
                case $cmd in restart) _giftunnel_words --no-wait --dialog ;; show) _giftunnel_words --json ;;
                  wait) _giftunnel_words --timeout ;; esac
              fi ;;
            start)
              if [ "$n" -eq 2 ]; then _giftunnel_profiles; else _giftunnel_words --force --no-wait --dialog; fi ;;
            status)
              _giftunnel_words --json --active --names --port --state
              [ "$n" -eq 2 ] && _giftunnel_profiles ;;
            new) _giftunnel_words $setopts ;;
            update)
              if [ "$n" -eq 2 ]; then _giftunnel_profiles
              elif [ "$n" -eq 3 ]; then _giftunnel_words host --delete --at $setopts
              elif [ "${COMP_WORDS[3]}" = host ]; then
                if [ "$n" -eq 4 ]; then _giftunnel_lines "$(giftunnel __hosts 2>/dev/null)"
                elif [ "$prev" = --when-network ]; then _giftunnel_networks
                elif [ "$prev" = --config-file ]; then _giftunnel_files
                else _giftunnel_words --config-file --no-config-file --when-network --any-network --timeout --at --remove; fi
              else _giftunnel_words --at $setopts; fi ;;
            export)
              if [ "$n" -eq 2 ]; then _giftunnel_profiles
              elif [ "$prev" = --to ]; then _giftunnel_files
              else _giftunnel_words --to --force; fi ;;
            import)
              if [ "$n" -eq 2 ]; then
                local f names=
                for f in ~/.config/giftunnel/profiles/*.json; do
                  [ -e "$f" ] && f=${f##*/} && names="$names${f%.json}"$'\n'
                done
                _giftunnel_lines "$names"; _giftunnel_files '*.json'
              else _giftunnel_words --name; fi ;;
            networks)
              if [ "$n" -eq 2 ]; then _giftunnel_words --json add-current add rename use-current forget
              else
                case $sub in
                  rename|use-current|forget) [ "$n" -eq 3 ] && _giftunnel_networks ;;
                esac
                case $sub in
                  add-current) _giftunnel_words --router ;;
                  use-current) [ "$n" -gt 3 ] && _giftunnel_words --any-router ;;
                  add) case " ${COMP_WORDS[*]} " in *" --ssid "*) ;; *) [ "$n" -gt 3 ] && _giftunnel_words --ssid ;; esac ;;
                  forget) [ "$n" -gt 3 ] && _giftunnel_words --yes ;;
                esac
              fi ;;
            auto)
              if [ "$n" -eq 2 ]; then _giftunnel_words on off; else _giftunnel_words --no-wait; fi ;;
            log)
              if [ "$prev" = --profile ]; then _giftunnel_profiles; else _giftunnel_words -f --follow --profile; fi ;;
            save)
              if [ "$prev" = --network ]; then _giftunnel_networks
              else _giftunnel_words --overwrite --network; _giftunnel_profiles; fi ;;
            reload)
              if [ "$n" -eq 2 ]; then _giftunnel_words profiles general
              elif [ "$sub" = profiles ] && [ "$prev" = --network ]; then _giftunnel_networks
              elif [ "$sub" = profiles ]; then _giftunnel_words --network; _giftunnel_profiles; fi ;;
            config)
              if [ "$n" -eq 2 ]; then _giftunnel_words \#(GeneralSettings.keys.joined(separator: " "))
              elif [ "$n" -eq 3 ]; then
                case $sub in
                  cutOn.sleepLongerThanMinutes) _giftunnel_words never ;;
                  cutOn.*|notifications.*) _giftunnel_words on off ;;
                  toggleAutoConnectShortcut) _giftunnel_words none ;;
                  logs.directory|defaults.sshPath) _giftunnel_files ;;
                esac
              fi ;;
            launch-at-login) [ "$n" -eq 2 ] && _giftunnel_words on off ;;
            duplicate)
              if [ "$n" -eq 2 ]; then _giftunnel_profiles; else _giftunnel_words --name; fi ;;
            completion) [ "$n" -eq 2 ] && _giftunnel_words zsh bash ;;
          esac
        }
        complete -o filenames -F _giftunnel giftunnel
        """#
}
