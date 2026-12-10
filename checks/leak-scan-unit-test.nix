# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/leak-scan-unit-test.nix
#
# BUILD-TIME, no VM: the unit tests of `tools/leak-scan` (tests/test_leak_scan.py):
# pattern and allow-list parsing, masking, file:line reporting, the git, history
# and sweep modes. Plain Python `unittest`, nothing outside the build sandbox.
{ pkgs, src }:

pkgs.runCommand "nixtest-leak-scan-unit-tests"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.git
    ];
  }
  ''
    set -euo pipefail
    cp -r ${src} work
    chmod -R u+w work
    cd work
    export HOME=$TMPDIR
    python3 -I -m unittest discover -s tests -v
    touch $out
  ''
