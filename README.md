# nixtest

Shared test **fixtures** for the `nix*` repositories in this project family.
The flake's `lib` output exposes plain Nix functions only: there is no NixOS
module, no `enable` option, no systemd unit, and nothing that acts on a host.
Each function is called from a consumer's own evaluation with `pkgs` (and, for
the disk fixture, `lib`) supplied directly, and returns inert data — a disk
image derivation, device paths, shell-script strings, or a list of check
records — for the consumer's own test to use. The fixtures do not decide what
a consumer asserts; this repository's own `checks` exercise them only to prove
that they work.

Four fixtures ship:

| Function | Source | Shape |
|----------|--------|-------|
| `lib.mkEfiDisk` | `lib/efi-disk.nix` | Raw GPT disk with an ESP and optional slot partitions; returns a derivation, device paths and a `nixosTest` node fragment |
| `lib.mkBrokenDisk` | `lib/broken-disk.nix` | Two shell scripts plus a disk size and kernel-module list, for use inside a booted `nixosTest` node |
| `lib.mkPurityChecks` | `lib/purity.nix` | Checks that a caller's module is pure data; returns check records |
| `lib.mkLeakCheck` | `lib/leak.nix` | Build-time scan of a source tree for shared private patterns |

## Flake outputs

| Output | Contents |
|--------|----------|
| `lib` | `mkEfiDisk`, `mkBrokenDisk`, `mkPurityChecks`, `mkLeakCheck`, and `leakPatterns` |
| `checks` | The seven checks described under [Checks and tests](#checks-and-tests) |
| `formatter` | `nixfmt-rfc-style` |

The flake defines no `packages`, `nixosModules`, `homeManagerModules` or
`systemManagerModules` output. `checks` and `formatter` are defined for
`x86_64-linux` only.

## Fixtures

### `lib.mkEfiDisk`

Assembles a raw GPT disk image with a FAT32 EFI System Partition and an
optional series of raw partitions after it. Assembly runs entirely inside the
ordinary Nix build sandbox: `sgdisk`, `mkfs.vfat` and `mtools` write bytes
straight into plain files, so no mount, root or kernel module is needed.

The UKI is always placed at `EFI/BOOT/BOOTX64.EFI`, the UEFI removable-media
fallback path. That is the path firmware tries when no boot-manager entries
exist, which is the situation in a fresh OVMF NVRAM store.

| Argument | Type | Default | Purpose |
|----------|------|---------|---------|
| `pkgs` | package set | required | Packages used by the disk-assembly derivation |
| `lib` | nixpkgs library | required | List and string helpers |
| `ukiFile` | path or derivation | required | One `.efi` payload, placed at `EFI/BOOT/BOOTX64.EFI` |
| `espSizeMiB` | integer or `null` | `null` | Fixed ESP size in MiB; `null` computes it from the byte size of `ukiFile` and every `extraEspFiles` entry plus 16 MiB |
| `extraEspFiles` | attribute set of ESP path to file/derivation | `{ }` | Additional files copied onto the ESP; parent directories are created automatically |
| `slots` | list of `{ name; sizeMiB ? null; content ? null; }` | `[ ]` | Raw GPT partitions after the ESP, in list order. `content` is copied verbatim with `dd`; a slot with no `content` requires an explicit `sizeMiB` and remains zero-filled |

| Returned attribute | Type | Contents |
|--------------------|------|----------|
| `diskImage` | derivation | Builds `disk.img` |
| `espDevice` | string | Always `/dev/vda1` |
| `slotDevices` | list of strings | `/dev/vda2`, `/dev/vda3`, ... in slot order |
| `node` | module fragment | Sets `virtualisation.useEFIBoot = true`, `virtualisation.directBoot.enable = false`, `virtualisation.mountHostNixStore = false`, and `virtualisation.fileSystems = lib.mkForce { }` |

The `node` fragment contains only plain values, so it can be merged into a
test node without conflicting with a caller's own list-valued settings. It
does not set `boot.initrd.availableKernelModules` or decide how a booted
system selects among slots; those remain the caller's concern.

### `lib.mkBrokenDisk`

Produces a synthetic LUKS2 container with a filesystem and a marker file.
Unlike `mkEfiDisk`, this fixture is not a disk-image derivation: opening a
LUKS container needs device-mapper and the `dm-crypt`/`dm_mod` kernel
modules, which the build sandbox does not provide. It therefore returns two
shell scripts meant to run inside an already-booted `nixosTest` node against
one of that node's extra virtio disks.

`formatScript` creates the LUKS2 container, formats it, mounts it, writes the
marker and closes it. `rediscoverScript` finds the container cold by `blkid`
type `crypto_LUKS`, asserts that it is the expected device, opens it, mounts
it and checks the marker. Neither script calls `machine.succeed`; the calling
test does that. `checks/fixtures-boot-vm-test.nix` does execute both scripts
in its VM.

| Argument | Type | Default | Purpose |
|----------|------|---------|---------|
| `device` | string | `"/dev/vdb"` | Block device the scripts operate on |
| `filesystem` | one of `ext2`, `ext3`, `ext4`, `btrfs`, `xfs`, `vfat` | `"ext4"` | Selects the matching `mkfs` command; any other value throws at evaluation |
| `passphrase` | string | `"nixtest-broken-disk-passphrase"` | LUKS passphrase used by both scripts |
| `mapperName` | string | `"nixtest-broken-disk"` | Device-mapper name |
| `mountPoint` | string | `"/mnt/nixtest-broken-disk"` | Mount point used by both scripts |
| `markerName` | string | `"proof.txt"` | Marker file written inside the filesystem |
| `markerContent` | string | `"hello-from-nixtest-broken-disk"` | Marker contents verified after rediscovery |
| `diskSizeMiB` | integer | `300` | Size in MiB to add to the caller's own `virtualisation.emptyDiskImages` |

| Returned attribute | Type | Contents |
|--------------------|------|----------|
| `device` | string | The value passed in |
| `diskSizeMiB` | integer | The value passed in |
| `kernelModules` | list of strings | `[ "dm-crypt" "dm_mod" ]` |
| `formatScript` | string | Bash script that creates the container |
| `rediscoverScript` | string | Bash script that rediscovers and verifies it |

The caller must place `diskSizeMiB` in its own `virtualisation.emptyDiskImages`
list and merge `kernelModules` into `boot.kernelModules`; the fixture does not
choose a device index or merge a node fragment.

### `lib.mkPurityChecks`

Tests a caller's own module against a definition of "pure data". It returns a
list of `{ name; ok; detail; }` records and does not assert anything itself.
A module is treated as pure data when all of the following hold:

- Its module function does not bind a `pkgs` formal argument, checked with
  `builtins.functionArgs`.
- Composing it alone with a realistic, non-default `populatedConfig` changes
  none of the watched surfaces compared with the same bare stub system
  without the module. The default surfaces are `systemd.services` and
  `environment.systemPackages`; `extraSurfaces` adds more.
- For the two default surfaces only, the module's source text with `#`
  comment lines removed does not contain the literal option path.
- Every path in `factPaths` evaluates to plain, serialisable data: strings
  without store context, numbers, booleans, `null`, or lists/attribute sets
  of those.
- Every path in `factPaths` is non-empty under `populatedConfig`, so the
  plain-data check is not vacuous.

Declaring `options` and `config.assertions` is not a violation. A decoy module
commits each violation on purpose, and the comparison checks have companion
meta-tests proving they can fail. `checks/fixtures/purity-fixture-test.nix` runs the
fixture against a compliant table, a violating table, and the compliant table
with an empty `populatedConfig`.

| Argument | Type | Default | Purpose |
|----------|------|---------|---------|
| `lib` | nixpkgs library | required | List and string helpers |
| `nixpkgs` | nixpkgs source | required | Used to import `nixos/lib/eval-config.nix` |
| `system` | string | required | System passed to `eval-config.nix`, for example `"x86_64-linux"` |
| `label` | string | required | Prefix for every emitted check name |
| `modulePath` | path | required | The single module file under test |
| `bareStubs` | module | required | Minimum module set that lets `eval-config.nix` evaluate without a real machine |
| `populatedConfig` | module | required | Realistic, non-default use of the module's options |
| `extraSurfaces` | list of `{ path; value; decoy; }` | `[ ]` | Additional surfaces to compare and to test with the decoy |
| `factPaths` | list of strings | `[ ]` | Dotted option paths that must evaluate to plain data and be populated |

### `lib.mkLeakCheck` and `lib.leakPatterns`

`lib.mkLeakCheck` returns a derivation that scans a source tree and fails the
build if any shared private pattern appears. The scan is a text scan, not an
information-flow proof: a value that is split, encoded or generated at
evaluation time is not detected.

`lib.leakPatterns` is the shared list of extended regular expressions, exposed
read-only so that consumers can inspect it instead of duplicating it. The
patterns cover private IPv4 ranges, a personal home path and account name,
private hostnames, hardware serials and private mail addresses. Public author
URLs and the public author name are deliberately not patterns.

| Argument | Type | Default | Purpose |
|----------|------|---------|---------|
| `name` | string | `"leak-check"` | Derivation name |
| `src` | path or derivation | required | Source tree to scan |
| `exclude` | list of strings | `[ ]` | Relative paths under `src` to skip; a file is skipped exactly, a directory with everything beneath it |
| `extraPatterns` | list of strings | `[ ]` | Additional extended regular expressions, appended to the shared list |

The scanner walks every regular file under `src`, skipping `.git` directories
and the top-level `flake.lock`, prints `file:line:matching-text` for each hit,
and exits non-zero if any pattern matches. The internal module also
returns a `scan` derivation used by this repository's own meta-tests; the
flake's `lib` exposes only `mkLeakCheck` and `leakPatterns`.

## Option paths

The flake defines no NixOS modules, so it exposes no module options. The only
`mkOption`/`mkEnableOption` declarations in the repository are inside
self-test fixtures; none is exported by the flake and none can collide with a
real option namespace.

| Option path | Type | Default | Purpose | Declared in |
|-------------|------|---------|---------|-------------|
| `purityCheckDecoy.enable` | boolean (`mkEnableOption`) | `false` | Decoy toggle used only to prove the meta-tests fire | `lib/purity.nix` |
| `purityFixture.entries` | `attrsOf` submodule | `{ }` | Synthetic pure-data fact table for the positive self-test | `checks/fixtures/pure-table.nix` |
| `purityFixture.entries.<name>.value` | `str` | required (no default) | The fact carried by an entry | `checks/fixtures/pure-table.nix` |
| `purityFixture.entries.<name>.note` | `nullOr str` | `null` | Free text about an entry; never branched on | `checks/fixtures/pure-table.nix` |
| `purityFixtureImpure.entries` | `attrsOf attrs` | `{ }` | Synthetic violating table for the negative self-test | `checks/fixtures/impure-table.nix` |

## Usage

Add the flake as an input:

```nix
{
  inputs.nixtest.url = "git+https://git.corbet.ch/corbet-nix/nixtest-corbet-ch.git?allRefs=1";
}
```

`mkEfiDisk` and `mkBrokenDisk` are used from a consumer's own check file:

```nix
# checks/my-vm-test.nix
{ pkgs, lib, nixtest, myUki }:
let
  efiDisk = nixtest.lib.mkEfiDisk {
    inherit pkgs lib;
    ukiFile = myUki; # any single .efi payload
    # espSizeMiB, extraEspFiles and slots are optional.
  };

  broken = nixtest.lib.mkBrokenDisk {
    device = "/dev/vdb";
    filesystem = "ext4";
  };
in
pkgs.testers.nixosTest {
  name = "my-vm-test";
  nodes.machine = {
    imports = [ efiDisk.node ];
    boot.kernelModules = broken.kernelModules;
    virtualisation.emptyDiskImages = [ broken.diskSizeMiB ];
    # The caller must also declare fileSystems that match what is on the
    # disk, for example a root tmpfs and a read-only squashfs on
    # (builtins.elemAt efiDisk.slotDevices 0).
  };
  testScript = ''
    import os, shutil
    tmp = os.path.join(os.environ.get("TMPDIR", "."), "disk.img")
    shutil.copy("${efiDisk.diskImage}/disk.img", tmp)
    os.environ["NIX_DISK_IMAGE"] = tmp
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("""${broken.formatScript}""")
    machine.succeed("""${broken.rediscoverScript}""")
  '';
}
```

`mkLeakCheck` returns a derivation, so it can be placed directly under
`checks`:

```nix
{
  checks.x86_64-linux.leak-check = nixtest.lib.mkLeakCheck {
    inherit pkgs;
    src = self;
    name = "leak-check";
    # exclude = [ "docs/example-with-placeholders.md" ];
    # extraPatterns = [ "acme-internal\\.example" ];
  };
}
```

`mkPurityChecks` returns records rather than a derivation; a caller decides
how to turn them into a check:

```nix
# { pkgs, lib, nixpkgs, system, ... }:
let
  results = nixtest.lib.mkPurityChecks {
    inherit lib nixpkgs system;
    label = "my-module";
    modulePath = ./modules/my-module.nix;
    bareStubs = { /* fileSystems, boot.loader, system.stateVersion, ... */ };
    populatedConfig = { myModule.entries.example.value = "x"; };
    factPaths = [ "myModule.entries" ];
  };
  failures = builtins.filter (r: !r.ok) results;
in
if failures != [ ] then
  throw "purity checks failed"
else
  pkgs.runCommand "my-module-purity" { } "touch $out"
```

## Integration with sibling repositories

- **Inputs taken:** `nixpkgs` (`nixos-unstable`) only. No sibling `nix*`
  repository is a flake input, so this repository cannot depend on a consumer.
- **Consumers:** `nixiac` and `nixstorage` list this repository as a flake
  input.
- **Described consumers:** the fixture headers name `nixboot` and `nixrescue`
  as the intended consumers of `lib.mkEfiDisk`. `nixrescue`'s slot-selection
  and pointer-file logic is deliberately not reproduced here; the fixture
  returns raw partitions and device paths for that consumer to use.

Because the flake has no module outputs, consumers use the functions through
`nixtest.lib` rather than importing a module.

## Checks and tests

The flake defines `checks` for `x86_64-linux` only. Seven check outputs exist:

| Check | Kind | What it verifies |
|-------|------|------------------|
| `eval-tests` | Evaluation-time assertions | Twelve shape and validation assertions over both disk fixtures: device paths, slot ordering, the `node` settings, the `diskImage` derivation, `mkBrokenDisk` defaults, filesystem selection, and both validation throws |
| `purity-fixture-test` | Evaluation-time assertions | Assertions over three `mkPurityChecks` runs (the passing check reports their count): a compliant table passes, a violating table trips every named check, and an empty `populatedConfig` trips the non-vacuous check. Each run performs three `eval-config.nix` evaluations; the assertions build nothing and boot nothing |
| `esp-contents-test` | Build-time, no VM | Builds a disk with `extraEspFiles` and two slots, then extracts the ESP and both partitions with `sgdisk` and `mtools` and compares them byte-for-byte with the inputs, including an all-zero slot |
| `fixtures-boot-vm-test` | Build-time NixOS VM | Boots a NixOS toplevel, packed into a UKI with `ukify` and squashed onto one slot, through real OVMF firmware; verifies the system marker and that `/nix/store` is the read-only squashfs slot; then runs the broken-disk format and cold-rediscover scripts on the same node |
| `leak-check-self` | Build-time, no VM | Runs `mkLeakCheck` over this repository's own source; excludes `lib/leak.nix` and `checks/fixtures/leak` |
| `leak-check-detects` | Build-time, no VM | Proves the scanner fails on the dirty fixture with exactly two `file:line` hits, passes on the clean fixture, and that `exclude` suppresses a real hit |
| `leak-check-neutral` | Build-time, no VM | Proves that a documentation address, a generic home path and the public author name do not match |

Run the checks from the repository root:

```sh
nix flake check
```

A single check can be built by name:

```sh
nix build .#checks.x86_64-linux.esp-contents-test
```

The Forgejo workflows run the shared ccid runner. `.ci/ccid.toml` declares the
check selections: `.forgejo/workflows/ci.yml` runs `native` and `list` on
pushes to `main` and on pull requests, and `.forgejo/workflows/heavy.yml` runs
`all-systems` on manual dispatch.

## Licence

Outbound licence is `MIT OR Apache-2.0`. See `LICENSE-MIT` and `LICENSE-APACHE`; every source file carries `SPDX-License-Identifier: MIT OR Apache-2.0`.
