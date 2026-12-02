{
  description = "Bash compatibility layer for fish shell";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
      in {
        packages.default = pkgs.rustPlatform.buildRustPackage {
          pname = "reef";
          version = "0.3.0";

          src = ./.;

          cargoLock.lockFile = ./Cargo.lock;

          nativeBuildInputs = [ pkgs.installShellFiles ];

          postInstall = ''
            # Fish functions → vendor_functions.d
            install -Dm644 fish/functions/export.fish $out/share/fish/vendor_functions.d/export.fish
            install -Dm644 fish/functions/unset.fish $out/share/fish/vendor_functions.d/unset.fish
            install -Dm644 fish/functions/declare.fish $out/share/fish/vendor_functions.d/declare.fish
            install -Dm644 fish/functions/local.fish $out/share/fish/vendor_functions.d/local.fish
            install -Dm644 fish/functions/readonly.fish $out/share/fish/vendor_functions.d/readonly.fish
            install -Dm644 fish/functions/shopt.fish $out/share/fish/vendor_functions.d/shopt.fish
            install -Dm644 fish/functions/fish_command_not_found.fish $out/share/fish/vendor_functions.d/fish_command_not_found.fish

            # conf.d
            install -Dm644 fish/conf.d/reef.fish $out/share/fish/vendor_conf.d/reef.fish
          '';

          meta = with pkgs.lib; {
            description = "Bash compatibility layer for fish shell";
            homepage = "https://github.com/ZStud/reef";
            license = licenses.mit;
            maintainers = [ ];
            mainProgram = "reef";
          };
        };

        devShells = rec {
          default = pkgs.mkShell {
            packages = with pkgs; [
              bash
              cargo
              fish
              just
              jujutsu
              openssh
              rustc
            ];
            shellHook = ''
              just
            '';
          };

          interactive = pkgs.mkShell {
            inputsFrom = [ default ];
            packages = [ pkgs.tmux ];
          };
        };
      }
    );
}
