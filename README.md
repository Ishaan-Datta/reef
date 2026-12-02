# reef

Bash compatibility layer for the [fish shell][fish]. Paste Bash commands
directly into an interactive Fish 4.0 or newer session. Reef shows the original
Bash in the terminal and records it in Fish history.

Reef translates common Bash syntax to fish and falls back to Bash when a command
cannot be translated.

On ANSI terminals, Reef displays the submitted Bash beside your prompt.
When Reef cannot safely position the text, it displays it on the following line.

- Shell builtins such as `export` and `unset`
- Bash loops, conditionals, and arithmetic expansion
- Sourcing Bash scripts and importing exported environment changes

## Usage

Run these commands at an interactive fish prompt.

```bash
export PATH="/opt/bin:$PATH"
for name in alpha beta; do echo "$name"; done
echo "Two plus two is $((2 + 2))"
```

Check whether Reef is active and optionally preview how it will run Bash commands.

```fish
reef status
reef confirm on
```

## Commands

```
reef on                    # enable reef (default)
reef off                   # disable — raw fish, no translation
reef status                # show current settings
reef confirm on            # preview translations before executing
reef confirm off           # execute immediately (default)
reef persist off           # fresh bash each command (default)
reef persist state         # exported vars persist across commands
reef persist full          # keep Bash functions and aliases, sync Fish exports and directory
```

Any setting command accepts `--silent` to suppress the confirmation echo:

```
reef on --silent           # enable without printing to terminal
reef persist full --silent # start coprocess quietly
reef confirm on --silent   # enable confirm mode quietly
```

The flag works in any position (`reef --silent off`, `reef persist --silent state`, etc.). Status queries and error messages are never silenced.

## NixOS configuration

Add Reef to your system flake inputs.

```nix
inputs.reef.url = "github:Ishaan-Datta/reef";
```

Pass `inputs` to your modules through `specialArgs`, then add the package to your
NixOS configuration.

```nix
{ inputs, pkgs, ... }:

{
  programs.fish.enable = true;
  environment.systemPackages = [
    inputs.reef.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];
}
```

Add the packaged fish integration to `wrappers.fish.plugins`:

```nix
{
  src = reefPackage;
  configDirs = [
    "share/fish/vendor_functions.d"
    "share/fish/vendor_conf.d"
  ];
  completionDirs = [ ];
}
```

Add any persistent configuration commands for reef in your `shellInit`:

```fish
if functions -q reef; and command -q reef
  reef persist full --silent
end
```

## Development

Build the package from a local checkout and check the binary version.

```sh
nix build
./result/bin/reef --version
```

Run the test suite in the development shell.

```sh
nix develop --command just test
```

With tmux installed, run the terminal regression in the development shell.

```sh
nix develop --command just test-interactive
```

Use `nix develop .#interactive` to get tmux from Nix.
Set `REEF_ASYNC_PROMPT_FILE` to the plugin's `conf.d/__async_prompt.fish` file
to exercise the same regression with fish-async-prompt.

## License

[MIT](LICENSE)

[fish]: https://fishshell.com
