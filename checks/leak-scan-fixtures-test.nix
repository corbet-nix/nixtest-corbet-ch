# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/leak-scan-fixtures-test.nix
#
# BUILD-TIME, no VM: the meta-test for `lib.mkLeakCheck` and the `leak-scan`
# package. A comparison that has never been shown capable of failing is an
# assumption, not a check, so this drives the packaged scanner against three
# committed fixture trees, every value in them invented:
#
#   fixtures/leak/dirty    -- three private values on three lines; must exit 1
#                             and print `file:line`, never the value itself.
#   fixtures/leak/clean    -- neutral values of the same shapes; must exit 0.
#   fixtures/leak/allowed  -- a hit that its own `.leak-allow` explains; must
#                             exit 0, and exit 1 once the allow-list is off.
#
# It also proves the scanner refuses to run without patterns, and that
# `mkLeakCheck` builds over the clean tree.
{
  pkgs,
  leak-scan,
  mkLeakCheck,
}:

let
  patterns = ./fixtures/leak/patterns.txt;
  clean = ./fixtures/leak/clean;
  cleanCheck = mkLeakCheck {
    inherit pkgs;
    patternsFile = patterns;
    src = clean;
    name = "nixtest-leak-check-clean";
  };
in
pkgs.runCommand "nixtest-leak-scan-fixtures"
  {
    nativeBuildInputs = [ leak-scan ];
    inherit cleanCheck;
  }
  ''
    set -euo pipefail
    echo "── clean tree: must pass ──"
    leak-scan --patterns ${patterns} ${clean}

    echo "── dirty tree: must fail with exactly three file:line hits, values masked ──"
    set +e
    report=$(leak-scan --patterns ${patterns} ${./fixtures/leak/dirty} 2>/dev/null)
    status=$?
    set -e
    printf '%s\n' "$report"
    [ "$status" -eq 1 ] || { echo "dirty tree: expected exit 1, got $status" >&2; exit 1; }
    [ "$(printf '%s\n' "$report" | grep -c '^private\.txt:[0-9]*: ')" -eq 3 ] \
      || { echo "dirty tree: expected exactly three hits" >&2; exit 1; }
    if printf '%s\n' "$report" | grep -q -e 'box-alpha' -e '203\.0\.113' -e '/home/alice'; then
      echo "dirty tree: a private value was printed" >&2
      exit 1
    fi

    echo "── allowed tree: the allow-list explains the hit ──"
    leak-scan --patterns ${patterns} ${./fixtures/leak/allowed}
    set +e
    leak-scan --patterns ${patterns} --no-allow ${./fixtures/leak/allowed} >/dev/null 2>&1
    status=$?
    set -e
    [ "$status" -eq 1 ] || { echo "allowed tree without its allow-list: expected exit 1, got $status" >&2; exit 1; }

    echo "── no pattern file: must refuse (exit 2) ──"
    set +e
    env -u LEAK_PATTERNS_FILE leak-scan ${clean} >/dev/null 2>&1
    status=$?
    set -e
    [ "$status" -eq 2 ] || { echo "no patterns: expected exit 2, got $status" >&2; exit 1; }

    echo "── mkLeakCheck over the clean tree builds ──"
    echo "built: $cleanCheck"
    [ -e "$cleanCheck" ] || { echo "mkLeakCheck output is missing" >&2; exit 1; }

    touch $out
  ''
