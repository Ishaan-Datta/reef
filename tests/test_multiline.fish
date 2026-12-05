#!/usr/bin/env fish

set -l root (path resolve (path dirname (status filename))/..)
set -q REEF_BIN; or set -l REEF_BIN "$root/target/debug/reef"
if not test -x "$REEF_BIN"
    echo "test_multiline: reef binary not found at $REEF_BIN" >&2
    exit 1
end
set -gx PATH (path dirname "$REEF_BIN") $PATH
set -g fish_history ''

function fish_should_add_to_history
    return 1
end

builtin source "$root/fish/conf.d/reef.fish"

set -g __test_input ''
set -g __test_replacement
set -g __test_chained false
set -g __test_reader_execute false

# Model the editor. The terminal test exercises the real repaint and history.
function commandline
    if test (count $argv) -eq 0
        printf '%s\n' "$__test_input"
    else if test "$argv[1]" = -r
        set -g __test_replacement "$argv[3]"
    else if test "$argv[1]" = --paging-mode
        return 1
    else if test "$argv[1]" = -f; and contains -- execute $argv[2..]
        set -g __test_reader_execute true
    else
        echo "unexpected commandline invocation: $argv" >&2
        return 1
    end
end

function fail --argument-names message
    echo "test_multiline: $message" >&2
    exit 1
end

function reset_case --argument-names input
    set -g __test_input "$input"
    set -e __test_replacement
    set -e __test_atuin_input
    set -g __test_capture_count 0
    set -g __test_chained false
    set -g __test_reader_execute false
end

function _atuin_preexec --on-event fish_preexec
    set -g __test_atuin_input "$argv[1]"
    set -g __test_capture_count (math $__test_capture_count + 1)
end

function check_atuin_capture --argument-names expected
    test "$__test_replacement" = "$__reef_submission_token"; or fail 'editor did not receive the dispatcher'
    emit fish_preexec "$__test_replacement" >/dev/null
    test "$__test_atuin_input" = "$expected"; or fail 'Atuin did not receive the original Bash input'
    test "$__test_capture_count" = 1; or fail 'Atuin hook ran more than once'
end

if fish_should_add_to_history
    fail 'Reef replaced the existing history filter'
end

function __test_default_enter
    set -g __test_enter_mode default
end

function __test_insert_enter
    set -g __test_enter_mode insert
end

bind --preset -M default \r execute
bind --preset -M insert \r execute
bind --user -M default \r __test_default_enter
bind --user -M insert \r __test_insert_enter
__reef_setup
for mode in default insert
    set -g fish_bind_mode $mode
    __reef_chain_enter
    test "$__test_enter_mode" = "$mode"; or fail "did not chain to the $mode Enter handler"
end

function __reef_chain_enter
    set -g __test_chained true
end

__reef_setup_atuin

set -g reef_enabled true
set -g reef_confirm false
set -g reef_persist_mode off

# The issue #8 reproducer must be passed to Bash with all newlines intact.
set -l loop 'for ((i=0; i<5; i++)); do
    echo "$i"
done'
reset_case "$loop"
__reef_execute
set -l expected "__reef_run_bash bash-exec -- "(string escape -- "$loop")
test "$__reef_pending_command" = "$expected"; or fail 'C-style loop fallback mismatch'
check_atuin_capture "$loop"
test "$__test_reader_execute" = true; or fail 'fallback was not submitted to the reader'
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
set expected "__reef_run_bash bash-exec -- "(string escape -- "$trailing")
test "$__reef_pending_command" = "$expected"; or fail 'trailing newlines changed'
check_atuin_capture "$trailing"

# Comments and heredoc boundaries are line-sensitive and must remain intact.
set -l heredoc '# leading comment
cat <<'"'"'EOF'"'"'
hello
EOF'
reset_case "$heredoc"
__reef_execute
string match -q '__reef_run_bash bash-exec*' -- "$__reef_pending_command"; or fail 'heredoc did not use Bash fallback'
check_atuin_capture "$heredoc"
set -l heredoc_output (eval "$__test_replacement" 2>&1 | string collect)
test "$heredoc_output" = hello; or fail 'heredoc quoting changed'

# Quoted newlines and sequential state changes also bypass translation.
set -l exports 'export REEF_MULTILINE="first
second"
printf "%s\\n" "$REEF_MULTILINE"'
reset_case "$exports"
__reef_execute
string match -q '__reef_run_bash bash-exec*' -- "$__reef_pending_command"; or fail 'multiline export did not use Bash fallback'
check_atuin_capture "$exports"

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
set -q __reef_pending_command; or fail 'one-line Bash was not translated'
not string match -q '__reef_run_bash*' -- "$__reef_pending_command"; or fail 'one-line Bash unexpectedly bypassed translation'
check_atuin_capture "$one_line"

reset_case " $one_line"
__reef_execute
test "$__reef_original_command" = " $one_line"; or fail 'submission dropped the history exclusion prefix'
check_atuin_capture " $one_line"

reset_case "$one_line"
__reef_execute
emit fish_preexec 'echo native'
test "$__test_atuin_input" = 'echo native'; or fail 'Atuin received a stale original command'
emit fish_preexec "$__test_replacement"
test "$__test_atuin_input" = "$__test_replacement"; or fail 'Atuin reused an already consumed rewrite'

# A failing Bash command still exports variables and changes directory.
set -g __test_dir (mktemp -d); or fail 'could not create test directory'
function cleanup_case --on-event fish_exit
    cd /
    rm -r -- "$__test_dir"
end
set -l original_dir "$PWD"
set -l bash_dir (string replace -a "'" "'\\''" -- "$__test_dir")
set -l failing "export REEF_MULTILINE_TEST=applied
cd '$bash_dir'
(exit 42)"

reset_case "$failing"
__reef_execute
eval "$__test_replacement"
test $status = 42; or fail 'fresh Bash status was lost'
test "$REEF_MULTILINE_TEST" = applied; or fail 'fresh Bash export was lost'
test "$PWD" = "$__test_dir"; or fail 'fresh Bash directory change was lost'
cd "$original_dir"

# Stateful execution carries the same argument and keeps its failing status.
set -g reef_persist_mode state
set -g __reef_state_file "$__test_dir/state file"
reset_case "$failing"
__reef_execute
string match -q "__reef_run_bash bash-exec --state-file *" -- "$__reef_pending_command"; or fail 'state fallback was not selected'
check_atuin_capture "$failing"
eval "$__test_replacement"
test $status = 42; or fail 'stateful Bash status was lost'
test -s "$__reef_state_file"; or fail 'Bash state was not saved'
cd "$original_dir"

set -g reef_persist_mode full
set -g __reef_daemon_socket "$__test_dir/bash socket"
set -gx REEF_DAEMON_AT_START stale
command reef daemon start --socket "$__reef_daemon_socket"; or fail 'could not start daemon'
set -e REEF_DAEMON_AT_START
command reef daemon exec --socket "$__reef_daemon_socket" -- '[[ ! -v REEF_DAEMON_AT_START ]]'
or fail 'daemon kept an export removed before the first command'
reset_case "$failing"
__reef_execute
string match -q '__reef_run_bash daemon exec *' -- "$__reef_pending_command"; or fail 'daemon fallback was not selected'
check_atuin_capture "$failing"
eval "$__test_replacement"
test $status = 42; or fail 'daemon Bash status was lost'
reset_case 'export REEF_MULTILINE_TEST=updated; (exit 127)'
__reef_execute
eval "$__test_replacement"
test $status = 127; or fail 'explicit Bash status 127 was lost'
test "$REEF_MULTILINE_TEST" = updated; or fail 'daemon discarded the environment on explicit status 127'

# Keep Bash definitions while Fish loads, reloads, and unloads project state.
set -l project "$__test_dir/project 'name'"\n
set -l changes "$__test_dir/daemon changes"
mkdir -p -- "$project"; or fail 'could not create project directory'
touch "$project/project-marker"; or fail 'could not create project marker'
__reef_run_bash daemon exec --socket "$__reef_daemon_socket" -- 'shopt -s expand_aliases
REEF_BASH_LOCAL=kept
reef_test_function() { [[ $REEF_BASH_LOCAL == kept ]]; }
alias reef_test_alias=reef_test_function'; or fail 'could not define Bash function and alias'

reset_case 'reef_test_alias'
__reef_execute
eval "$__test_replacement"; or fail 'Bash-only alias did not run through the Fish dispatcher'

__reef_run_bash daemon exec --socket "$__reef_daemon_socket" -- 'reef_test_127() { export REEF_TEST_127=applied; return 127; }'
or fail 'could not define a Bash function that returns 127'
reset_case 'reef_test_127'
__reef_execute
eval "$__test_replacement"
test $status = 127; or fail 'Bash function status 127 was lost'
test "$REEF_TEST_127" = applied; or fail 'a Bash function returning 127 was treated as missing'

set -gx REEF_PROJECT_LOAD first
set -gx REEF_PROJECT_REMOVE present
cd "$project"; or fail 'could not enter project directory'
command reef daemon exec --socket "$__reef_daemon_socket" -- 'reef_test_alias && [[ -f project-marker && $REEF_PROJECT_LOAD == first && $REEF_PROJECT_REMOVE == present ]]' > "$changes"
or fail 'daemon did not see Fish project state or retain Bash definitions'
test ! -s "$changes"; or fail 'daemon sent Fish project state back as changes'

set -gx REEF_PROJECT_LOAD "reload: it's café"\n'and a \ backslash'
set -e REEF_PROJECT_REMOVE
command reef daemon exec --socket "$__reef_daemon_socket" -- 'reef_test_alias && [[ -f project-marker && -v REEF_PROJECT_LOAD && ! -v REEF_PROJECT_REMOVE ]]' > "$changes"
or fail 'daemon did not reconcile changed and removed Fish exports'
test ! -s "$changes"; or fail 'daemon sent the Fish reload back as changes'

__reef_run_bash daemon exec --socket "$__reef_daemon_socket" -- 'export REEF_ROUND_TRIP="$REEF_PROJECT_LOAD" REEF_TEST_PATH=":/first dir:/second dir:" REEF_EMPTY=""; unset REEF_PROJECT_LOAD; cd ..'
or fail 'daemon could not apply Bash changes'
test "$REEF_ROUND_TRIP" = "reload: it's café"\n'and a \ backslash'; or fail 'daemon changed the value during the round trip'
test (string join : -- $REEF_TEST_PATH) = ':/first dir:/second dir:'; or fail 'daemon changed PATH entries'
set -q REEF_EMPTY; and test -z "$REEF_EMPTY"; or fail 'daemon lost an empty export'
not set -q REEF_PROJECT_LOAD; or fail 'daemon lost a Bash unset'
test "$PWD" = "$__test_dir"; or fail 'daemon lost a Bash directory change'

cd "$original_dir"; or fail 'could not leave project directory'
command reef daemon exec --socket "$__reef_daemon_socket" -- 'reef_test_alias && [[ ! -e project-marker && ! -v REEF_PROJECT_LOAD ]]' > "$changes"
or fail 'daemon did not follow Fish out of the project'
test ! -s "$changes"; or fail 'daemon sent the Fish directory change back as a change'

reset_case 'export REEF_MULTILINE_TEST=terminating; exit 43'
__reef_execute
eval "$__test_replacement"
test $status = 43; or fail 'terminating Bash status was lost'
cd "$original_dir"

set -l env_file "$__test_dir/reef-env.sh"
printf '%s\n' 'export REEF_MULTILINE_TEST=sourced' "cd '$bash_dir'" 'return 17' > "$env_file"
reset_case "source '$env_file'"
__reef_execute
check_atuin_capture "source '$env_file'"
eval "$__test_replacement"
test $status = 17; or fail 'Bash source status was lost'
test "$REEF_MULTILINE_TEST" = sourced; or fail 'Bash source export was lost'
test "$PWD" = "$__test_dir"; or fail 'Bash source directory change was lost'

# Exercise the real CLI transport as one argument, not just wrapper creation.
set -l output ("$REEF_BIN" bash-exec -- "$loop" 2>&1 >/dev/null | string collect)
test "$output" = "0
1
2
3
4"; or fail 'bash-exec transport changed multiline execution'

echo 'test_multiline: ok'
