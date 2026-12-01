[private]
default:
    @just --list --unsorted

build:
    cargo build

test: build
    cargo test
    fish -n fish/conf.d/reef.fish
    env REEF_BIN="$PWD/target/debug/reef" fish --no-config tests/test_multiline.fish

check:
    cargo check
    fish -n fish/conf.d/reef.fish tests/test_multiline.fish
