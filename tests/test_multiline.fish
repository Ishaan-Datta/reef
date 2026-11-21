#!/usr/bin/env fish

set -l root (path resolve (path dirname (status filename))/..)
set -q REEF_BIN; or set -l REEF_BIN "$root/target/debug/reef"
if not test -x "$REEF_BIN"
    echo "test_multiline: reef binary not found at $REEF_BIN" >&2
    exit 1
end
set -gx PATH (path dirname "$REEF_BIN") $PATH

source "$root/fish/conf.d/reef.fish"

set -g __test_input ''
set -g __test_replacement
set -g __test_chained false

# Model the parts of the interactive reader used by __reef_execute.
function commandline
    if test (count $argv) -eq 0
        printf '%s\n' "$__test_input"
    else if test "$argv[1]" = -r
        set -g __test_replacement "$argv[3]"
    else
        echo "unexpected commandline invocation: $argv" >&2
        return 1
    end
end

function __reef_chain_enter
    set -g __test_chained true
end

function fail --argument-names message
    echo "test_multiline: $message" >&2
    exit 1
end

function reset_case --argument-names input
    set -g __test_input "$input"
    set -e __test_replacement
    set -e __reef_display_original
    set -e __reef_bash_original
    set -g __test_chained false
end

set -g reef_enabled true
set -g reef_confirm false
set -g reef_display bash
set -g reef_history_mode bash
set -g reef_persist_mode off

# The issue #8 reproducer must be passed to Bash with all newlines intact.
set -l loop 'for ((i=0; i<5; i++)); do
    echo "$i"
done'
reset_case "$loop"
__reef_execute
set -l expected "reef bash-exec -- '"$loop"' | source"
test "$__test_replacement" = "$expected"; or fail "C-style loop fallback mismatch\nexpected: $expected\nactual:   $__test_replacement"
test "$__reef_bash_original" = "$loop"; or fail 'multiline history value changed'
not set -q __reef_display_original; or fail 'unsafe display rewrite enabled for multiline input'
test "$__test_chained" = true; or fail 'fallback was not executed'
set -l wrapped_output (eval "$__test_replacement" 2>&1 | string collect)
test "$wrapped_output" = "0
1
2
3
4"; or fail 'generated Fish fallback changed multiline execution'

# Trailing newlines in the interactive buffer must not be trimmed.
set -l trailing (printf '%s\n\n' "$loop" | string collect -N)
reset_case "$trailing"
__reef_execute
set expected "reef bash-exec -- '"$trailing"' | source"
test "$__test_replacement" = "$expected"; or fail 'trailing newlines changed'
test "$__reef_bash_original" = "$trailing"; or fail 'trailing newlines changed in history'

# Comments and heredoc boundaries are line-sensitive and must remain intact.
set -l heredoc '# leading comment
cat <<'"'"'EOF'"'"'
hello
EOF'
reset_case "$heredoc"
__reef_execute
string match -q 'reef bash-exec*' -- "$__test_replacement"; or fail 'heredoc did not use Bash fallback'
test "$__reef_bash_original" = "$heredoc"; or fail 'heredoc newlines changed'

# Quoted newlines and sequential state changes also bypass translation.
set -l exports 'export REEF_MULTILINE="first
second"
printf "%s\\n" "$REEF_MULTILINE"'
reset_case "$exports"
__reef_execute
string match -q 'reef bash-exec*' -- "$__test_replacement"; or fail 'multiline export did not use Bash fallback'
test "$__reef_bash_original" = "$exports"; or fail 'quoted newlines changed'

# Native Fish multiline syntax must still go through Fish unchanged.
set -l native_fish 'for i in 1 2
    echo $i
end'
reset_case "$native_fish"
__reef_execute
not set -q __test_replacement; or fail 'native Fish multiline command was replaced'
test "$__test_chained" = true; or fail 'native Fish command was not executed natively'

# Ordinary one-line Bash keeps the fast translation path.
set -l one_line 'for ((i=0; i<2; i++)); do echo "$i"; done'
reset_case "$one_line"
__reef_execute
set -q __test_replacement; or fail 'one-line Bash was not translated'
not string match -q 'reef bash-exec*' -- "$__test_replacement"; or fail 'one-line Bash unexpectedly bypassed translation'

# State mode and full daemon mode must preserve the same script argument.
set -g reef_persist_mode state
set -g __reef_state_file /tmp/reef-test-state
reset_case "$loop"
__reef_execute
string match -q "reef bash-exec --state-file /tmp/reef-test-state -- *" -- "$__test_replacement"; or fail 'state fallback was not selected'
string match -q "*$loop*" -- "$__test_replacement"; or fail 'state fallback changed multiline input'

set -g reef_persist_mode full
set -g __reef_daemon_socket /tmp/reef-test.sock
reset_case "$loop"
__reef_execute
string match -q '__reef_daemon_or_fish /tmp/reef-test.sock *' -- "$__test_replacement"; or fail 'daemon fallback was not selected'
string match -q "*$loop*" -- "$__test_replacement"; or fail 'daemon fallback changed multiline input'

# Exercise the real CLI transport as one argument, not just wrapper creation.
set -l output ("$REEF_BIN" bash-exec -- "$loop" 2>&1 >/dev/null | string collect)
test "$output" = "0
1
2
3
4"; or fail 'bash-exec transport changed multiline execution'

echo 'test_multiline: ok'
