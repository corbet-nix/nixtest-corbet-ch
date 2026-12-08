# SPDX-License-Identifier: MIT OR Apache-2.0
# lib/leak.nix -- `lib.mkLeakCheck`
#
# The fourth fixture in this repo, and the second that tests a CALLER'S OWN
# source rather than assembling a disk: given a source tree about to be
# published, it fails the build if any of a shared list of private patterns
# appears in it. Public author URLs (github.com/julian-corbet) and the name
# "Julian Y. Richard Corbet" are deliberately NOT patterns -- those are meant
# to be published; the patterns below are the things that are not.
#
# A fixture, never a runner: like `mkPurityChecks`, this returns a derivation
# and asserts nothing itself. The caller owns where it lands and what `src`
# and `exclude` mean for its own tree. `scan` is exported separately so a
# caller can prove the mechanism has teeth without building a derivation.
#
# ── What this does NOT prove ────────────────────────────────────────────────
#
# This is a text scan, not an information-flow proof. A secret that is split
# across lines, encoded, or generated at evaluation time is invisible to it.
# It is a cheap, fast-failing backstop for the specific, already-known values
# this family must never publish -- not a substitute for reviewing what you
# publish.
#
# ── Arguments ───────────────────────────────────────────────────────────────
#
#   pkgs            -- from the caller's own evaluation.
#   name            -- derivation name; conventionally "leak-check" or a
#                      caller-specific variant of it.
#   src             -- the source tree to scan (a store path or a directory).
#   exclude         -- relative paths under `src` to skip: a file is skipped
#                      by exact path, a directory together with its contents.
#   extraPatterns   -- additional extended regular expressions, appended to the
#                      shared list. One expression per line is handed to
#                      `grep -f`.
{ pkgs }:

let
  inherit (pkgs) lib;

  # The shared list. Extended regular expressions, one per line when written
  # to the pattern file. Keep this the only copy: consumers that need to know
  # the list read `lib.leakPatterns`, not a re-typed duplicate.
  defaultPatterns = [
    "192\\.168\\.42\\."
    "100\\.64\\."
    "/home/richc"
    "\\brichc\\b"
    "corbet\\.internal"
    "DPMH1P3"
    "U4323QE"
    "admin@sys\\.corbet\\.ch"
    "julian\\.corbet@gmail\\.com"
    "/solid/homes"
    "corbet-archlxc"
    "corbet-elitebook"
    "corbet-server"
  ];

  patternsText =
    patterns: lib.concatStringsSep "\n" (lib.filter (p: p != "") patterns) + "\n";

  patternsFile = patterns: pkgs.writeText "leak-patterns" (patternsText patterns);

  # One shell script, shared by `scan` and by `mkLeakCheck`, so the exported
  # teeth-test and the real check can never drift apart.
  #
  # Usage: leak-scan <directory> [exclude-relative-path...]
  #
  # Prints `file:line:matching-line` for every hit and exits 1 if any pattern
  # matched. Never prints anything but the matching line itself: no context,
  # no source excerpt.
  mkScanner =
    patterns:
    pkgs.writeShellScriptBin "leak-scan" ''
      set -euo pipefail
      export PATH=${
        lib.makeBinPath [
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnugrep
        ]
      }:$PATH

      if [ "$#" -lt 1 ]; then
        echo "usage: leak-scan <directory> [exclude-relative-path...]" >&2
        exit 2
      fi

      dir=''${1%/}
      shift

      if [ ! -d "$dir" ]; then
        echo "leak-scan: not a directory: $dir" >&2
        exit 2
      fi

      patterns=${lib.escapeShellArg (patternsFile patterns)}

      find_args=(
        "$dir"
        -type f
        -not -path "$dir/.git"
        -not -path "$dir/.git/*"
        -not -path "*/.git/*"
        -not -path "$dir/flake.lock"
      )

      for exclude in "$@"; do
        exclude=''${exclude#./}
        exclude=''${exclude%/}
        [ -n "$exclude" ] || continue
        find_args+=(
          -not -path "$dir/$exclude"
          -not -path "$dir/$exclude/*"
        )
      done

      mapfile -d "" -t files < <(find "''${find_args[@]}" -print0)

      if [ "''${#files[@]}" -eq 0 ]; then
        exit 0
      fi

      set +e
      grep -HIEn -f "$patterns" -- "''${files[@]}"
      status=$?
      set -e

      case "$status" in
        0)
          echo "leak-scan: private pattern(s) found under $dir" >&2
          exit 1
          ;;
        1)
          exit 0
          ;;
        *)
          echo "leak-scan: grep failed with status $status" >&2
          exit "$status"
          ;;
      esac
    '';
in
{
  patterns = defaultPatterns;

  # The teeth-test handle: `scan <dir>` on its own uses the shared list.
  scan = mkScanner defaultPatterns;

  mkLeakCheck =
    {
      name ? "leak-check",
      src,
      exclude ? [ ],
      extraPatterns ? [ ],
    }:
    let
      scanner = mkScanner (defaultPatterns ++ extraPatterns);
    in
    pkgs.runCommand name
      {
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnugrep
        ];
      }
      ''
        ${scanner}/bin/leak-scan ${lib.escapeShellArg "${src}"} ${lib.escapeShellArgs exclude}
        touch $out
      '';
}
