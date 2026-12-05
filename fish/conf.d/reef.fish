# reef — bash compatibility layer for fish shell
# This file is loaded by fish on startup via conf.d

if not set -q reef_enabled
    set -g reef_enabled true
end

# Persistence mode: off (default) = fresh bash each T3 invocation
#                   state = exported vars persist via state file
#                   full  = persistent bash coprocess (everything persists)
if not set -q reef_persist_mode
    set -g reef_persist_mode off
end

# Confirm mode: off (default) = execute immediately
#               on = show translation/passthrough and prompt before executing
if not set -q reef_confirm
    set -g reef_confirm false
end

# Chain to the previous function-based Enter handler in this keymap.
function __reef_chain_enter
    set -l handler $__reef_default_enter_handler
    if test "$fish_bind_mode" = insert
        set handler $__reef_insert_enter_handler
    end

    if set -q handler[1]; and functions -q $handler
        $handler
    else
        commandline -f execute
    end
end

# Fish must execute a command to preserve its status and job control. This
# invisible separator is the name of a function, never the user's source code.
set -g __reef_submission_token " "\u2063

function __reef_restore_submission_hooks
    for name in $__reef_submission_hooks
        functions --erase $name
        if functions --query __reef_saved_$name
            functions --copy __reef_saved_$name $name
            functions --erase __reef_saved_$name
        end
    end
    set -e __reef_submission_hooks
end

function __reef_clear_submission
    __reef_restore_submission_hooks
    set -e __reef_original_command
    set -e __reef_pending_command
    set -e __reef_visible_prompt
    set -e __reef_visible_mode
end

function __reef_reset_submission --on-event fish_prompt --on-event fish_cancel
    if set -q __reef_pending_command
        __reef_clear_submission
    end
end

function __reef_replace_submission_hook --argument-names name
    functions --query $name; or return 0
    functions --copy $name __reef_saved_$name; or return 1
    set -ga __reef_submission_hooks $name
    functions --erase $name
    functions --copy __reef_submit_$name $name
end

function __reef_submit_fish_prompt
    # Command substitutions split prompt output the same way Fish does when
    # running its prompt functions. Keep the lines for the terminal to wrap.
    set -g __reef_visible_prompt (__reef_saved_fish_prompt $argv)
    printf '\u2063'
end

function __reef_submit_fish_mode_prompt
    set -g __reef_visible_mode (__reef_saved_fish_mode_prompt $argv)
end

function __reef_submit_fish_right_prompt
    # The right prompt can overlap the submitted text. Fish draws it normally
    # again as soon as the next editable prompt opens.
end

function __reef_submit_fish_should_add_to_history
    if test "$argv[1]" = "$__reef_submission_token"
        return 1
    end
    __reef_saved_fish_should_add_to_history $argv
end

function __reef_can_repaint_submission
    test -t 1; and test -n "$TERM"; and test "$TERM" != dumb
    and test "$COLUMNS" -ge 3
    and test -z "$SHELL_PROMPT_PREFIX"; and test -z "$SHELL_PROMPT_SUFFIX"
    and functions --query fish_prompt
    or return 1

    set -l handlers (functions --handlers)
    # Erasing an event handler also unregisters it from Fish.
    string match -qr -- '\s+(fish_prompt|fish_mode_prompt|fish_right_prompt)$' $handlers; and return 1

    # An earlier hook that prints can move the cursor away from the placeholder.
    # Fish's vi hook only sets the cursor shape. Direnv's hook is silent unless
    # it has queued an environment refresh for Enter.
    set -l silent_preexec fish_vi_cursor_handle_preexec
    if not set -q __direnv_export_again
        set silent_preexec "$silent_preexec|__direnv_export_eval_2"
    end
    set -l preexec (string match -rg -- '^fish_preexec\s+(\S+)$' $handlers |
        string match -rv -- "^($silent_preexec)\$")
    test "$preexec[1]" = __reef_present_submission
end

function __reef_record_history --argument-names original
    # Fish can offer a rejected history entry for immediate recall.
    builtin history delete --exact --case-sensitive -- "$__reef_submission_token"
    if functions --query fish_should_add_to_history
        fish_should_add_to_history "$original" >/dev/null; or return
    else if string match -q ' *' -- "$original"
        return
    end
    builtin history append -- "$original"
end

function __reef_present_submission --on-event fish_preexec
    if not set -q __reef_pending_command
        return
    end
    if test "$argv[1]" != "$__reef_submission_token"
        __reef_clear_submission
        return
    end

    __reef_restore_submission_hooks
    set -l lines (string split \n -- "$__reef_original_command")
    if set -q __reef_visible_prompt
        # Fish ends the one-row placeholder with a newline. Redraw just that
        # row, leaving earlier output and Fish's next prompt repaint alone.
        set -l prompt "$__reef_visible_prompt[-1]"
        printf '\e[A\r\e[K'
        if set -q __reef_visible_prompt[2]
            printf '%s' $__reef_visible_mode
            printf '%s\n' $__reef_visible_prompt[1..-2]
        else
            set prompt (printf '%s' $__reef_visible_mode "$prompt" | string collect -N)
        end
        printf '%s\e[m' "$prompt"

        # Fish aligns continuation lines with the end of the left prompt.
        if set -q lines[2]
            set -l prompt_width (string length --visible -- "$prompt")
            set -l padding (string repeat --count (math "$prompt_width[-1] % $COLUMNS") ' ')
            set lines[2..-1] "$padding"$lines[2..-1]
        end
    end
    # Leave terminal controls out of the transcript, but pass the exact input
    # to history and Bash.
    string replace -ra -- '[\x00-\x08\x0b-\x1f\x7f-\x9f]' '�' $lines
    __reef_record_history "$__reef_original_command"
end

function \u2063
    set -l previous_status $status
    set -q __reef_pending_command; or return 1
    set -l command "$__reef_pending_command"
    __reef_clear_submission
    __reef_return_status $previous_status
    eval "$command"
end

function __reef_return_status
    return $argv[1]
end

# Delegate capture to Atuin's existing hook, substituting the original text
# only for the matching rewrite. Atuin still owns the capture and completion.
function __reef_setup_atuin
    if functions -q __reef_atuin_preexec
        return
    end
    if not functions --handlers-type generic | string match -qr '^fish_preexec\s+_atuin_preexec$'
        return
    end
    functions --copy _atuin_preexec __reef_atuin_preexec; or return
    functions --erase _atuin_preexec

    function _atuin_preexec --on-event fish_preexec
        if set -q __reef_pending_command; and test "$argv[1]" = "$__reef_submission_token"
            set argv[1] "$__reef_original_command"
        end
        __reef_atuin_preexec $argv
    end
end

function __reef_submit --argument-names original replacement
    commandline -r -- "$__reef_submission_token"; or return
    set -g __reef_original_command "$original"
    set -g __reef_pending_command "$replacement"

    set -l repaint false
    if __reef_can_repaint_submission
        if __reef_replace_submission_hook fish_prompt
            and __reef_replace_submission_hook fish_right_prompt
            and __reef_replace_submission_hook fish_mode_prompt
            set repaint true
        else
            __reef_restore_submission_hooks
        end
    end
    if not __reef_replace_submission_hook fish_should_add_to_history
        __reef_clear_submission
        commandline -r -- "$original"
        return 1
    end
    if test "$repaint" = true
        commandline -f repaint execute
    else
        commandline -f execute
    end
end

function __reef_run_bash
    command reef $argv | builtin source
    return $pipestatus[1]
end

function __reef_daemon_or_fish --argument-names socket cmd
    __reef_run_bash daemon exec --socket "$socket" -- "$cmd"
    set -l daemon_exit $status
    if test $daemon_exit -eq 127
        eval "$cmd"
        return $status
    end
    return $daemon_exit
end

# --- Confirm Prompt ---
# Shows what reef will do and asks for Y/n confirmation.
# Temporarily rebinds Enter to default during `read` to prevent re-triggering
# __reef_execute (known fish issue: custom \r bindings intercept read input).
function __reef_confirm_prompt --argument-names type display_str
    if test "$reef_confirm" != true
        return 0
    end
    set -l arrow (set_color cyan)"  →"(set_color normal)
    switch $type
        case translate
            echo $arrow" fish: $display_str"
        case passthrough
            echo $arrow" bash passthrough (no fish equivalent)"
        case daemon
            echo $arrow" bash (persistent coprocess)"
        case source
            echo $arrow" bash source (env capture)"
    end

    # Temporarily rebind Enter to default so `read` can receive it
    bind \r execute
    bind \n execute
    bind -M insert \r execute 2>/dev/null
    bind -M insert \n execute 2>/dev/null

    read -l -P "  Execute? [Y/n] " answer
    set -l read_status $status

    # Restore reef's Enter binding
    bind \r __reef_execute
    bind \n __reef_execute
    bind -M insert \r __reef_execute 2>/dev/null
    bind -M insert \n __reef_execute 2>/dev/null

    if test $read_status -ne 0
        commandline -f repaint
        return 1
    end

    commandline -f repaint
    switch $answer
        case '' y Y yes Yes YES
            return 0
        case '*'
            return 1
    end
end

function __reef_execute
    __reef_clear_submission
    if test "$reef_enabled" != true; or not command -q reef; or commandline --paging-mode
        __reef_chain_enter
        return
    end

    # Remove the output newline while preserving every newline from the buffer.
    set -l commandline_output (commandline | string collect -N)
    set -l commandline_parts (string split -r -m 1 \n -- "$commandline_output")
    set -l cmd "$commandline_parts[1]"
    if test -z "$cmd"
        __reef_chain_enter
        return
    end

    # Intercept explicit Bash sources without replacing Fish's source builtin.
    if string match -qr '^\s*(source|\.)\s+' -- "$cmd"
        set -l source_file (string replace -r '^\s*(source|\.)\s+' '' -- "$cmd" | string trim)
        set source_file (string trim -c '"' -- "$source_file" | string trim -c "'")
        set source_file (string replace -r '^~' "$HOME" -- "$source_file")
        if test -f "$source_file"; and not string match -qr '\.fish$' -- "$source_file"
            if __reef_confirm_prompt source
                set -l safe_cmd (string escape -- "$cmd")
                __reef_submit "$cmd" "__reef_run_bash bash-exec --env-diff -- $safe_cmd"
            end
            return
        end
    end

    command reef detect --quick -- "$cmd" 2>/dev/null
    set -l bash_detected $status
    if test "$reef_persist_mode" = full; and set -q __reef_daemon_socket
        set -l first_word (string match -rg '^\s*([^\s|;&<>]+)' -- "$cmd")
        if test $bash_detected -eq 0; or begin; set -q first_word[1]; and not type -q -- "$first_word"; end
            set -l keep_127_output false
            if test $bash_detected -eq 0
                set keep_127_output true
            else if string match -qr -- '^[-A-Za-z0-9_./+:@%]+$' "$first_word"
                # Look up literal names before replacing Fish's command line.
                set -l lookup "\builtin type -t -- '$first_word' >/dev/null ||
                    \builtin declare -F -- command_not_found_handle >/dev/null ||
                    (\builtin exit 127)"
                __reef_run_bash daemon exec --socket "$__reef_daemon_socket" -- "$lookup"
                switch $status
                    case 0
                        set keep_127_output true
                    case 127
                        __reef_chain_enter
                        return
                    case '*'
                        return
                end
            end
            if __reef_confirm_prompt daemon
                set -l socket (string escape -- "$__reef_daemon_socket")
                set -l safe_cmd (string escape -- "$cmd")
                if test "$keep_127_output" = true
                    __reef_submit "$cmd" "__reef_run_bash daemon exec --socket $socket --keep-127-output -- $safe_cmd"
                else
                    __reef_submit "$cmd" "__reef_daemon_or_fish $socket $safe_cmd"
                end
            end
            return
        end
    end

    if test $bash_detected -ne 0
        __reef_chain_enter
        return
    end

    # Bash handles line-sensitive heredocs, comments, and continuations.
    if not string match -qr '\n' -- "$cmd"
        set -l translated (command reef translate -- "$cmd" 2>/dev/null | string collect -N)
        set -l translate_status $pipestatus[1]
        if test $translate_status -eq 0; and test -n "$translated"
            if __reef_confirm_prompt translate "$translated"
                __reef_submit "$cmd" "$translated"
            end
            return
        end
    end

    if __reef_confirm_prompt passthrough
        set -l safe_cmd (string escape -- "$cmd")
        set -l args ''
        if test "$reef_persist_mode" = state; and set -q __reef_state_file
            set args " --state-file "(string escape -- "$__reef_state_file")
        end
        __reef_submit "$cmd" "__reef_run_bash bash-exec$args -- $safe_cmd"
    end
end

# --- Cleanup on fish exit ---
function __reef_cleanup --on-event fish_exit
    __reef_clear_submission
    if set -q __reef_state_file; and test -f "$__reef_state_file"
        rm -f "$__reef_state_file"
    end
    if set -q __reef_daemon_socket
        command reef daemon stop --socket $__reef_daemon_socket 2>/dev/null
    end
end

# --- Toggle / Settings ---
function reef --description "reef: bash compatibility settings"
    # Check for --silent flag and strip it from argv
    set -l _silent false
    set -l _args
    for _a in $argv
        if test "$_a" = --silent
            set _silent true
        else
            set -a _args $_a
        end
    end
    set argv $_args

    switch "$argv[1]"
        case on enable
            set -g reef_enabled true
            test "$_silent" != true; and echo "reef: translation enabled"
        case off disable
            set -g reef_enabled false
            test "$_silent" != true; and echo "reef: translation disabled"
        case status ''
            set -l confirm_label (test "$reef_confirm" = true; and echo on; or echo off)
            if test "$reef_enabled" = true
                echo "reef: enabled (persist: $reef_persist_mode, confirm: $confirm_label)"
            else
                echo "reef: disabled (persist: $reef_persist_mode, confirm: $confirm_label)"
            end
        case display history
            if test "$_silent" != true
                echo "reef: Fish now manages display and history. Remove 'reef $argv[1]' from your config." >&2
            end
            return 0
        case persist
            switch "$argv[2]"
                case off
                    # Clean up state file
                    if set -q __reef_state_file; and test -f "$__reef_state_file"
                        rm -f "$__reef_state_file"
                        set -e __reef_state_file
                    end
                    # Stop daemon if running
                    if set -q __reef_daemon_socket
                        command reef daemon stop --socket $__reef_daemon_socket 2>/dev/null
                        set -e __reef_daemon_socket
                    end
                    set -g reef_persist_mode off
                    test "$_silent" != true; and echo "reef: persistence off (fresh bash each time)"
                case state
                    # Stop daemon if switching from full
                    if set -q __reef_daemon_socket
                        command reef daemon stop --socket $__reef_daemon_socket 2>/dev/null
                        set -e __reef_daemon_socket
                    end
                    set -g reef_persist_mode state
                    set -g __reef_state_file /tmp/reef-state-$fish_pid
                    test "$_silent" != true; and echo "reef: persistence → state (exported vars persist across commands)"
                case full
                    # Clean up state file if switching from state
                    if set -q __reef_state_file; and test -f "$__reef_state_file"
                        rm -f "$__reef_state_file"
                        set -e __reef_state_file
                    end
                    set -g reef_persist_mode full
                    set -g __reef_daemon_socket /tmp/reef-$fish_pid.sock
                    command reef daemon start --socket $__reef_daemon_socket
                    test "$_silent" != true; and echo "reef: persistence → full (persistent bash coprocess)"
                case status ''
                    echo "reef: persist mode: $reef_persist_mode"
                case '*'
                    echo "reef: unknown persist mode '$argv[2]' (use: off, state, full)"
            end
        case confirm
            switch "$argv[2]"
                case on
                    set -g reef_confirm true
                    test "$_silent" != true; and echo "reef: confirm → prompt before execution"
                case off
                    set -g reef_confirm false
                    test "$_silent" != true; and echo "reef: confirm → execute immediately"
                case '' status
                    if test "$reef_confirm" = true
                        echo "reef: confirm mode: on"
                    else
                        echo "reef: confirm mode: off"
                    end
                case '*'
                    echo "reef: unknown confirm mode '$argv[2]' (use: on, off)"
            end
        case '*'
            command reef $argv
    end
end

# --- Deferred Binding Setup ---
# Runs on first prompt so we load AFTER other tools (oh-my-posh, starship, etc.)
# that also bind Enter. This lets us capture their handler and chain to it.
function __reef_setup --on-event fish_prompt
    functions -e __reef_setup

    if string match -qr '^[0-3]\.' -- "$version"
        printf '%s\n' 'reef: interactive integration requires Fish 4.0 or newer' >&2
        return
    end

    __reef_setup_atuin

    for mode in default insert
        if test "$mode" = insert; and not bind -M $mode \r >/dev/null 2>&1
            continue
        end
        # Fish can list both the user binding and the preset for the same key.
        set -l previous (bind --user -M $mode \r 2>/dev/null | string match -r '\S+$')
        if not set -q previous[1]
            set previous (bind --preset -M $mode \r 2>/dev/null | string match -r '\S+$')
        end
        if set -q previous[1]; and test "$previous" != __reef_execute; and functions -q "$previous"
            set -l handler_name __reef_"$mode"_enter_handler
            set -g $handler_name "$previous"
        end
        bind -M $mode \r __reef_execute
        bind -M $mode \n __reef_execute
    end
end
