# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/leak-self-test.nix
#
# BUILD-TIME, no VM: `lib.mkLeakCheck` run over this repo's own source, which
# must pass -- the fixture library itself has to obey the rule it ships.
#
# Two exclusions, both deliberate:
#   lib/leak.nix          -- the shared pattern list IS the private strings;
#                            scanning it would always match itself.
#   checks/fixtures/leak  -- the deliberately dirty fixture tree, whose whole
#                            purpose is to contain what the check refuses.
#
# `src` is the flake's own `self`, passed in from flake.nix: a git-tracked
# store path, with no `.git` directory (which the scanner skips anyway).
{ pkgs, mkLeakCheck, src }:

mkLeakCheck {
  inherit pkgs src;
  name = "nixtest-leak-check-self";
  exclude = [
    "lib/leak.nix"
    "checks/fixtures/leak"
  ];
}
