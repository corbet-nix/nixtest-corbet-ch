# SPDX-License-Identifier: MIT OR Apache-2.0
# lib/leak.nix -- the packaged `leak-scan` tool and `lib.mkLeakCheck`
#
# The fourth fixture in this repo, and the second that tests a CALLER'S OWN
# source rather than assembling a disk: given a source tree about to be
# published, it fails the build if any private pattern appears in it.
#
# ── The tool knows no private value ─────────────────────────────────────────
#
# This repository is public, so the list of what must not be published cannot
# live here: a pattern file that names a private host IS the leak. The
# scanner (`tools/leak-scan`) therefore takes every pattern from a file the
# CALLER supplies, and refuses to run without one. The family's own list is
# private and lives with the deployment that owns the values; CI hands it to
# the tool (`--patterns FILE` or `$LEAK_PATTERNS_FILE`). What a repository may
# keep on purpose is declared in its own `.leak-allow`: one line per exception,
# a path glob, a kind and a reason.
#
# A fixture, never a runner: like `mkPurityChecks`, `mkLeakCheck` returns a
# derivation and asserts nothing itself. The caller owns where it lands.
#
# ── What this does NOT prove ────────────────────────────────────────────────
#
# This is a text scan, not an information-flow proof. A secret that is split
# across lines, encoded, or generated at evaluation time is invisible to it,
# and so is anything the pattern file does not name. It is a cheap,
# fast-failing backstop for known values, not a substitute for reviewing what
# is published.
#
# ── Arguments of `mkLeakCheck` ──────────────────────────────────────────────
#
#   pkgs          -- from the caller's own evaluation.
#   name          -- derivation name (default "leak-check").
#   src           -- the source tree to scan (a store path or a directory).
#   patternsFile  -- REQUIRED. A pattern file (see the header of
#                    tools/leak-scan for the syntax). There is no default: a
#                    scan with nothing to look for must not pass.
#   allowFile     -- optional allow-list; default is `.leak-allow` in `src`.
#   exclude       -- relative paths (globs) under `src` to skip.
{ pkgs }:

let
  inherit (pkgs) lib;

  # One Python 3 file with no dependencies; `git` is on its PATH for the
  # `--git`, `--history` and `--sweep` modes.
  leak-scan =
    pkgs.runCommand "leak-scan"
      {
        nativeBuildInputs = [
          pkgs.makeWrapper
          pkgs.python3
        ];
        meta.mainProgram = "leak-scan";
      }
      ''
        install -Dm755 ${../tools/leak-scan} $out/bin/leak-scan
        patchShebangs $out/bin/leak-scan
        wrapProgram $out/bin/leak-scan --prefix PATH : ${lib.makeBinPath [ pkgs.git ]}
      '';
in
{
  scan = leak-scan;

  mkLeakCheck =
    {
      name ? "leak-check",
      src,
      patternsFile ? null,
      allowFile ? null,
      exclude ? [ ],
    }:
    if patternsFile == null then
      throw "mkLeakCheck: `patternsFile` is required; the scanner holds no patterns of its own"
    else
      pkgs.runCommand name { nativeBuildInputs = [ leak-scan ]; } ''
        leak-scan --patterns ${patternsFile} \
          ${lib.optionalString (allowFile != null) "--allow ${allowFile}"} \
          ${lib.concatMapStringsSep " " (e: "--exclude ${lib.escapeShellArg e}") exclude} \
          ${src}
        touch $out
      '';
}
