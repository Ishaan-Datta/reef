#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)

terminal() {
    tmux -S "$tmp/tmux.sock" -f /dev/null "$@"
}

cleanup() {
    terminal kill-server 2>/dev/null || true
    # Async prompt workers may still be closing their cache files.
    for _ in {1..3}; do
        if rm -rf -- "$tmp" 2>/dev/null; then
            return
        fi
        sleep 0.1
    done
    rm -rf -- "$tmp"
}
trap cleanup EXIT

mkdir -p "$tmp/config/fish" "$tmp/data" "$tmp/cache"
cat > "$tmp/config/fish/config.fish" <<'FISH'
set -g fish_history reef_test
set -g fish_greeting ''
set -g fish_autosuggestion_enabled 0
set -g fish_transient_prompt 0
if test -n "$REEF_ASYNC_PROMPT_FILE"
    set -g fish_transient_prompt 1
end

function fish_prompt
    set -l previous_status $status
    set -l header 'left header'
    if test -n "$REEF_ASYNC_PROMPT_FILE"
        sleep 0.08
        if test -f "$REEF_TEST_PROMPT_REFRESH"
            set header 'left header refreshed'
        end
    end
    printf '%s\n\e[36mfish-%s> \e[m' "$header" $previous_status
end

function fish_right_prompt
    printf 'right-prompt'
end

function fish_mode_prompt
    printf '[%s] ' $fish_bind_mode
end

if status is-interactive
    fish_vi_key_bindings
    if test -n "$REEF_ASYNC_PROMPT_FILE"
        builtin source "$REEF_ASYNC_PROMPT_FILE"
    else
        function test_async_repaint --on-signal SIGUSR1
            commandline -f repaint
        end
    end

    function test_repaint_while_pending --on-variable __reef_pending_command
        if set -q __reef_pending_command
            kill -s SIGUSR1 $fish_pid
        end
    end

    function fish_should_add_to_history
        not string match -qr '^( |.*REEF_DENIED)' -- "$argv[1]"
    end

    function test_reef_history
        set -l original 'export REEF_TEST=hello
echo $REEF_TEST'

        set -l original_entry (builtin history search --exact --case-sensitive -- "$original" | string collect)
        set -l dispatcher_entry (builtin history search --exact --case-sensitive -- " "\u2063 | string collect)
        set -l denied_entry (builtin history search --contains -- REEF_DENIED | string collect)
        if test "$original_entry" = "$original"; and test -z "$dispatcher_entry"; and test -z "$denied_entry"
            echo HISTORY_OK
        else
            printf 'history original=%s dispatcher=%s denied=%s\n' \
                (string escape -- "$original_entry" "$dispatcher_entry" "$denied_entry")
        end
    end

    function test_snapshot_prompt
        set -g test_original_prompt (functions --no-details fish_prompt fish_right_prompt fish_mode_prompt)
        echo PROMPT_SAVED
    end

    function test_prompt_restored
        set -l current (functions --no-details fish_prompt fish_right_prompt fish_mode_prompt)
        if test "$current" = "$test_original_prompt"
            echo PROMPT_RESTORED
        end
    end

    set -p fish_function_path "$REEF_TEST_ROOT/fish/functions"
    builtin source "$REEF_TEST_ROOT/fish/conf.d/reef.fish"
end
FISH

pane=$(terminal new-session -d -c "$tmp" -x 56 -y 18 -s reef -P -F '#{pane_id}' env \
    "PATH=$root/target/debug:$PATH" \
    "XDG_CONFIG_HOME=$tmp/config" "XDG_DATA_HOME=$tmp/data" "XDG_CACHE_HOME=$tmp/cache" \
    "REEF_TEST_PROMPT_REFRESH=$tmp/prompt-refreshed" \
    "REEF_TEST_ROOT=$root" "REEF_ASYNC_PROMPT_FILE=${REEF_ASYNC_PROMPT_FILE:-}" \
    "$(fish --no-config -c 'status fish-path')" -i)

capture() {
    terminal capture-pane -p -J -S - -t "$pane" | sed 's/ *$//'
}

wait_for() {
    for _ in {1..100}; do
        if grep -Eq -- "$1" <<< "$(capture)"; then
            return
        fi
        sleep 0.05
    done
    printf 'test_interactive: missing %s\n' "$1" >&2
    capture >&2
    return 1
}

paste() {
    terminal set-buffer -- "$1"
    terminal paste-buffer -d -p -r -t "$pane"
}

enter() {
    terminal send-keys -t "$pane" Enter
}

submit() {
    wait_for_prompt
    paste "$1"
    enter
}

wait_for_prompt() {
    local mode=${1:-insert}
    local visible_prompt
    for _ in {1..100}; do
        visible_prompt=$(capture | sed '/^$/d' | tail -n 2)
        if grep -Eq "^\\[$mode\\] left header( refreshed)?$" <<< "$visible_prompt" &&
            grep -Eq '^fish-[0-9]+> +right-prompt$' <<< "$visible_prompt"; then
            return
        fi
        sleep 0.05
    done
    printf 'test_interactive: prompt did not return\n' >&2
    capture >&2
    return 1
}

submit 'reef persist full --silent'
submit 'reef persist status'
wait_for '^reef: persist mode: full$'
submit 'reef_missing_test ix'
wait_for '^fish: Unknown command: reef_missing_test$'
submit 'echo "MISSING_STATUS:$status"'
wait_for '^MISSING_STATUS:127$'
submit 'reef_missing_branch || echo FISH_RECOVERED'
wait_for '^fish: Unknown command: reef_missing_branch$'
wait_for '^FISH_RECOVERED$'
if [[ $(capture | grep -c '^fish: Unknown command: reef_missing_test$') != 1 ]] ||
    grep -Eq 'reef_missing_(test|branch): command not found|in function|called on line' <<< "$(capture)"; then
    printf 'test_interactive: missing command printed extra diagnostics\n' >&2
    capture >&2
    exit 1
fi
submit 'test_snapshot_prompt'
wait_for '^PROMPT_SAVED$'

submit 'export REEF_TEST=hello
echo $REEF_TEST'
wait_for '^hello$'
first_command='^fish-0> export REEF_TEST=hello( +right-prompt)?$'
wait_for "$first_command"
wait_for '^ {8}echo \$REEF_TEST$'

wait_for_prompt
paste "cat <<'EOF'
reef heredoc output
EOF"
# Add spaces in the editor because Fish can normalize indentation on paste.
terminal send-keys -t "$pane" Up Home Space Space
enter
wait_for '^fish-0> cat <<'
wait_for '^ {10}reef heredoc output$'
wait_for '^ {8}EOF$'
wait_for '^ {2}reef heredoc output$'

long=1234567890123456789012345678901234567890123456789012345678901234567890
submit "export REEF_LONG=$long
printf '%s\\n' \"\$REEF_LONG\"
touch \"\$REEF_TEST_PROMPT_REFRESH\"
(exit 42)"
wait_for "^fish-0> export REEF_LONG=$long$"
wait_for "^$long$"
if [[ -z ${REEF_ASYNC_PROMPT_FILE:-} ]]; then
    wait_for 'fish-42>.*right-prompt'
else
    wait_for '^\[insert\] left header refreshed$'
fi
submit 'echo "STATUS:$status"'
wait_for '^STATUS:42$'

submit 'export REEF_DENIED=yes'
submit 'test_reef_history'
wait_for '^HISTORY_OK$'
submit 'test_prompt_restored'
wait_for '^PROMPT_RESTORED$'

submit 'reef confirm on'
wait_for '^reef: confirm → prompt before execution$'
submit 'export REEF_NEVER=ran'
wait_for 'Execute\? \[Y/n\]'
terminal send-keys -t "$pane" n Enter
terminal send-keys -t "$pane" C-c
submit 'echo "CANCELLED:$REEF_NEVER"'
wait_for '^CANCELLED:$'

terminal send-keys -t "$pane" Escape
wait_for_prompt default
terminal send-keys -t "$pane" i
wait_for_prompt insert

transcript=$(capture)
if grep -Eq '__reef_run_bash|--keep-127-output' <<< "$transcript"; then
    printf 'test_interactive: found a Reef wrapper in the transcript\n' >&2
    exit 1
fi
if [[ $(grep -c '^hello$' <<< "$transcript") != 1 ]] ||
    [[ $(grep -Ec "$first_command" <<< "$transcript") != 1 ]]; then
    printf 'test_interactive: the command or output appeared more than once\n' >&2
    exit 1
fi

terminal send-keys -t "$pane" C-d
printf 'test_interactive: ok\n'
