# SPDX-License-Identifier: MIT OR Apache-2.0
{
  description = "nixtest - shared NixOS test FIXTURES for this project family: a raw-disk/UEFI-boot harness and a synthetic broken-disk harness, neither of them a runner.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # NOTHING ELSE. nixtest sits UNDER both nixboot and nixrescue in this
    # family's dependency order (see lib/efi-disk.nix's own header) -- it
    # must never depend on either, or the arrow this whole family's
    # placement rule is built on inverts. This flake's own `checks` prove
    # its fixtures against nixpkgs primitives directly (a plain
    # `nixosSystem` eval, `pkgs.systemdUkify`'s `ukify` tool called
    # directly), never against nixboot's or nixrescue's own modules.
  };

  outputs =
    { self, nixpkgs }:
    let
      lib = nixpkgs.lib;
      systems = [ "x86_64-linux" ];
      forAllSystems = f: lib.genAttrs systems f;
      pkgsFor = system: import nixpkgs { inherit system; };
    in
    {
      # ── Plain functions, not NixOS modules -- see the top-level README ──
      # for why this flake has no `nixosModules` at all. Each takes `pkgs`
      # (and, for the disk-assembly fixture, `lib`) directly from whatever
      # evaluation calls it, as plain functions: a plain function needs no
      # module system to merge its result into a caller's own config.
      lib = {
        mkEfiDisk = import ./lib/efi-disk.nix;
        mkBrokenDisk = import ./lib/broken-disk.nix;
        mkPurityChecks = import ./lib/purity.nix;

        # A plain-function fixture that also takes `pkgs` from its caller, as
        # the others do. `lib/leak.nix` is a function of `{ pkgs }` returning
        # `{ scan; mkLeakCheck; }`; only `mkLeakCheck` is surfaced here, and
        # the scanner itself is the `leak-scan` package below. The flake holds
        # no pattern list: every caller supplies its own pattern file.
        mkLeakCheck =
          args:
          (import ./lib/leak.nix { inherit (args) pkgs; }).mkLeakCheck (
            builtins.removeAttrs args [ "pkgs" ]
          );
      };

      # The scanner as a command: `nix run <nixtest>#leak-scan -- --patterns FILE .`
      packages = forAllSystems (system: {
        leak-scan = (import ./lib/leak.nix { pkgs = pkgsFor system; }).scan;
        default = self.packages.${system}.leak-scan;
      });

      apps = forAllSystems (system: {
        leak-scan = {
          type = "app";
          program = "${self.packages.${system}.leak-scan}/bin/leak-scan";
        };
        default = self.apps.${system}.leak-scan;
      });

      checks = forAllSystems (
        system:
        import ./checks {
          pkgs = pkgsFor system;
          inherit lib nixpkgs system;
          src = self;
          mkEfiDisk = self.lib.mkEfiDisk;
          mkBrokenDisk = self.lib.mkBrokenDisk;
          mkPurityChecks = self.lib.mkPurityChecks;
          mkLeakCheck = self.lib.mkLeakCheck;
          leak-scan = self.packages.${system}.leak-scan;
        }
      );

      formatter = forAllSystems (system: (pkgsFor system).nixfmt-rfc-style);
    };
}
