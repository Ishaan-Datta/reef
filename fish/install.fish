#!/usr/bin/env fish
# reef installer — copies fish components to the right places
#
# Usage:
#   fish install.fish              Install core functions + conf.d
#   fish install.fish --uninstall  Remove all reef-installed files

set -l fish_functions ~/.config/fish/functions
set -l fish_confd ~/.config/fish/conf.d
set -l script_dir (status dirname)
set -l uninstall false

# Parse flags
for arg in $argv
    switch $arg
        case --uninstall --remove
            set uninstall true
        case '*'
            echo "reef: unknown installer option '$arg'" >&2
            exit 2
    end
end

# Core reef files
set -l core_functions \
    export.fish \
    unset.fish \
    declare.fish \
    local.fish \
    readonly.fish \
    shopt.fish \
    fish_command_not_found.fish

if test $uninstall = true
    echo "reef: uninstalling..."
    for f in $core_functions
        if test -f $fish_functions/$f
            rm $fish_functions/$f
            echo "  removed $f"
        end
    end
    if test -f $fish_confd/reef.fish
        rm $fish_confd/reef.fish
        echo "  removed conf.d/reef.fish"
    end
    echo ""
    echo "reef: uninstalled. Restart fish or run 'exec fish' to deactivate."
    return 0
end

echo "reef: installing fish components..."

# Ensure directories exist
mkdir -p $fish_functions $fish_confd

# Install core function files
for f in $core_functions
    if test -f $script_dir/functions/$f
        cp $script_dir/functions/$f $fish_functions/$f
        echo "  installed $f"
    else
        echo "  warning: $f not found" >&2
    end
end

install -m644 "$script_dir/conf.d/reef.fish" "$fish_confd/reef.fish"; or exit 1
echo "  installed conf.d/reef.fish"

echo ""
echo "reef: fish components installed."

# Check for reef binary
if not command -q reef
    echo ""
    echo "reef: binary not found in PATH."
    echo "  Build and install it with:"
    echo "    cargo install --path ."
    echo "  Or copy target/release/reef to somewhere in your PATH."
end

echo ""
echo "reef: restart fish or run 'exec fish' to activate."
