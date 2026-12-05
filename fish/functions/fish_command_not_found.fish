function fish_command_not_found --on-event fish_command_not_found
    if not set -q __reef_cnf_active; and command -q reef
        set -g __reef_cnf_active true
        set -l cmd (string join " " -- $argv)

        # Try to translate the bash command to fish
        set -l translated (command reef translate -- "$cmd" 2>/dev/null)
        if test $status -eq 0; and test -n "$translated"
            set -l oneliner (string join "; " -- $translated)
            if test "$oneliner" != "$cmd"
                eval "$oneliner"
                set -l ret $status
                set -e __reef_cnf_active
                return $ret
            end
        else
            command reef bash-exec -- "$cmd" | builtin source
            set -l exit_code $pipestatus[1]
            if test $exit_code -ne 127
                set -e __reef_cnf_active
                return $exit_code
            end
        end
        set -e __reef_cnf_active
    end

    printf 'fish: Unknown command: %s\n' (string escape -- "$argv[1]") >&2
    return 127
end
