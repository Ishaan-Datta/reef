[private]
default:
    @just --list --unsorted

build:
    cargo build

test: build
    cargo test
    fish -n fish/conf.d/reef.fish
    env REEF_BIN="$PWD/target/debug/reef" fish --no-config tests/test_multiline.fish

test-interactive: build
    bash tests/test_interactive.sh

check:
    cargo check
    fish -n fish/conf.d/reef.fish
    fish -n tests/test_multiline.fish
    bash -n tests/test_interactive.sh
