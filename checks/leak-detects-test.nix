# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/leak-detects-test.nix
#
# BUILD-TIME, no VM: the meta-test for `lib.mkLeakCheck`. A comparison that
# has never been shown capable of failing is an assumption, not a check, so
# this drives the SAME scanner `mkLeakCheck` uses against two committed
# fixture trees:
#
#   fixtures/leak/dirty  -- one line each for a private address and a private
#                           home path; must exit 1 and print `file:line`.
#   fixtures/leak/clean  -- neutral values of the same shape; must exit 0.
#
# It also proves `exclude` suppresses a real hit, so a caller that excludes
# the pattern list itself is not silently disabling the whole check.
{ pkgs }:

let
  leak = import ../lib/leak.nix { inherit pkgs; };
  dirty = ./fixtures/leak/dirty;
  clean = ./fixtures/leak/clean;
in
pkgs.runCommand "nixtest-leak-check-detects"
  {
    nativeBuildInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
    ];
  }
  ''
    set -euo pipefail
    scan=${leak.scan}/bin/leak-scan

    echo "── clean tree: must pass ──"
    "$scan" ${clean}

    echo "── dirty tree: must fail, reporting file:line only ──"
    set +e
    scan_output=$("$scan" ${dirty} 2>&1)
    status=$?
    set -e
    printf '%s\n' "$scan_output"
    if [ "$status" -eq 0 ]; then
      echo "leak-detects: scanner exited 0 on a tree containing private values" >&2
      exit 1
    fi
    case "$scan_output" in
      *"private.txt:"*) ;;
      *)
        echo "leak-detects: failure did not name a file:line hit" >&2
        exit 1
        ;;
    esac
    hits=$(printf '%s\n' "$scan_output" | grep -c 'private\.txt:')
    if [ "$hits" -ne 2 ]; then
      echo "leak-detects: expected exactly 2 matching lines, got $hits" >&2
      exit 1
    fi

    echo "── exclude: the same hit must be suppressed ──"
    "$scan" ${dirty} private.txt

    touch $out
  ''
