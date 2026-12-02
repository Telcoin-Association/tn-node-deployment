# scripts-v2.3.1 (not released yet)

<!-- release: remove this paragraph when the release is cut, and give the title its month -->
`scripts-v2.3.1` will follow `scripts-v2.3.0`. It is not cut yet. This note collects what has
merged into `main` since `scripts-v2.3.0`; `update-scripts.sh` and the installer keep installing
`scripts-v2.3.0` until the release is tagged. Its serial and dates are set then, and its number
may still change.

So far it holds maintainer tooling only: a helper that moves the `tn-p2p-allow-sync` pin in
`lib/common.sh` to a release it has verified first. Nothing a host installs changes, and
`update-scripts.sh` does not track `tools/`.

## What changed

### tools/pin-p2p-allow.sh

`bash tools/pin-p2p-allow.sh TAG`, run on the maintainer's machine, does what the pin recipe did
by hand (#110):

1. Checks with `gh` that release `TAG` of `Telcoin-Association/tn-p2p-allow-sync` is published
   and not a draft, and that its `release.yaml` run of the release event completed with
   conclusion `success` and a green `verify-release` job. A release published with
   `GITHUB_TOKEN` starts no such run; the helper then prints the
   `gh workflow run release.yaml ... -f mode=verify` dispatch and takes the green run's URL as
   `--run-url URL`. `--no-run-check` skips `gh`, and the commit message then says the run was
   not checked.
2. Downloads `SHA256SUMS` and `SHA256SUMS.asc` from the release over https and verifies the
   signature against `lib/release-keys` with the functions a host runs (`_tn_release_keyring`,
   `_tn_release_sig_ok`), so a key that is not in the repository cannot pin.
3. Checks that `SHA256SUMS` has the shape the installer takes, one tarball line and nothing
   else, and that it names the `x86_64-unknown-linux-musl` tarball.
4. Rewrites the two `readonly` lines `TN_P2P_ALLOW_VERSION` and `TN_P2P_ALLOW_TARBALL_SHA256`
   of `lib/common.sh` and nothing else. A pin that already holds both values is left alone;
   `TAG` pinned with another hash is refused.
5. Lists the lines of `README.md`, `OPERATOR.md` and `CHANGELOG.md` that name the old tag,
   reminds about the `COMMON_VERSION` bump, and prints the
   `chore(lib): pin tn-p2p-allow-sync TAG` commit message with the release URL and the run URL.

`--check` verifies the pin `lib/common.sh` holds (steps 2 and 3) and writes nothing, the first
step of a review. `--release-dir DIR` reads `DIR/TAG/SHA256SUMS` and its `.asc` offline,
`--base-url URL` names another https host, and `--common FILE` edits the pin lines of another
file. Exit 0 is ok, 1 refused, 2 the check could not run. The helper leaves
`lib/common.sh.sha256` alone: the `chore(release)` commit refreshes the sidecars with
`tools/gen-checksums.sh`. bash 3.2 safe; nothing under `tools/` is updater-tracked.

`tools/tests/pin_p2p_allow_test.sh` runs the helper under `tools/tests/run.sh` against a
synthetic release and keys under `TN_TEST_TMP`: the usage refusals, an offline move and its
re-run, `--check`, a bad signature, a key that is not in the keyring, an extra `SHA256SUMS`
line, a release with no x86_64 tarball, a missing release, a `gh` stand-in for the draft, the
missing run, the unfinished run, the failed run and the missing `verify-release` job, and the
https path through a `curl` stand-in. Every case leaves the real `lib/common.sh` unchanged.
