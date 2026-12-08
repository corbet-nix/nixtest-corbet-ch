# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/leak-neutral-test.nix
#
# BUILD-TIME, no VM: the false-positive direction of `lib.mkLeakCheck`. A
# documentation address (192.0.2.10, TEST-NET-1), a generic home path
# (/home/user), and the public author name ("Julian Y. Richard Corbet") are
# all values this family publishes on purpose. None of them may match the
# shared pattern list, or the check would fail every consumer that carries
# the public byline.
{ pkgs }:

let
  leak = import ../lib/leak.nix { inherit pkgs; };
in
pkgs.runCommand "nixtest-leak-check-neutral"
  {
    nativeBuildInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
    ];
  }
  ''
    set -euo pipefail

    echo "── neutral values: must NOT match ──"
    ${leak.scan}/bin/leak-scan ${./fixtures/leak/clean}

    touch $out
  ''
