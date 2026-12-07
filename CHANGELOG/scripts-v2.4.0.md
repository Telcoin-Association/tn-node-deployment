# scripts-v2.4.0 (not released yet)

<!-- release: remove this paragraph when the release is cut, and give the title its month -->
`scripts-v2.4.0` will follow `scripts-v2.3.0`. It is not cut yet. This note collects what has
merged into `main` since `scripts-v2.3.0`; `update-scripts.sh` and the installer keep installing
`scripts-v2.3.0` until the release is tagged. Its serial and dates are set then, and its number
may still change.

So far it holds automatic encrypted backups of a node's keys. A validator, observer or worker
gateway encrypts its keys on the host to public recipients the operator chooses and uploads only
the ciphertext to storage the operator chooses, when the keys change and once a day. Nobody else,
the Telcoin Association included, can decrypt the archives.

It also holds maintainer tooling: a helper that moves the `tn-p2p-allow-sync` pin in
`lib/common.sh` to a release it has verified first. Nothing a host installs changes with it, and
`update-scripts.sh` does not track `tools/`.

## What changed

### setup-backup 1.0.1, lib/backup 1.0.1 and lib/tn-key-backup 1.1.0

- `setup-backup.sh enable --role validator|observer|gateway --node-name NAME --destination REMOTE --recipients-file FILE`
  turns backups on. It installs age v1.4.0 and rclone v1.76.0 from their GitHub releases, only
  when each archive's sha256 matches the pin in `lib/backup.sh`, writes the settings and starts
  `telcoin-key-backup.path`, `.timer` and `.service`, then runs the first backup.
- A validator or observer backs up `node-keys/` and `node-info.yaml`; a gateway backs up
  `/etc/telcoin/gateway/` and, behind Caddy, Caddy's data dir. The BLS passphrase is never in an
  archive.
- The destination is any rclone remote: Amazon S3, Google Cloud Storage, Azure Blob Storage, or
  storage in your own server room. The upload uses the host's own identity and skips every read,
  list and head request, so an identity that may only add objects is enough. S3 Object Lock is
  optional (`--s3-object-lock-mode`, `--s3-object-lock-retain-days`).
- There are no default recipients. `enable` refuses fewer than `--min-recipients` (default 2).
- The recipients are age public keys, all post-quantum (`age1pq1...`, hybrid ML-KEM-768 +
  X25519, what `age-keygen` makes in age 1.4) or all X25519 (`age1...`): age refuses to mix
  them, and so does the backup. Post-quantum keys are built to resist a future quantum computer
  opening an archive someone kept. Before an upload the run checks one stanza of that kind per
  recipient in the archive's header.
- A run that finds nothing changed since the last upload uploads nothing (`unchanged`). A run
  refuses a cleartext `node-keys/bls.key`, a missing `bls.kw`, and anything in `node-keys/` that
  is not a regular file or directory.
- `setup-backup.sh detect` reports the cloud the host runs in and the identity rclone would sign
  in with. The destination is always given, never guessed. `status` and `run` check and back up
  now; `disable` removes the backups from the host, and the uploaded archives stay.
- [docs/key-backup.md](../docs/key-backup.md) is the operator guide: storage for each cloud and
  on premises, restore, changing recipients, exit codes, and what a compromised host can and
  cannot do.

### update-scripts 2.2.3

- `update-scripts.sh` updates `setup-backup.sh`, `lib/backup.sh` and `lib/tn-key-backup.sh`.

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
file. The helper leaves `lib/common.sh.sha256` alone: the `chore(release)` commit refreshes the
sidecars with `tools/gen-checksums.sh`. bash 3.2 safe; nothing under `tools/` is
updater-tracked.

`tools/tests/pin_p2p_allow_test.sh` runs the helper under `tools/tests/run.sh` against a
synthetic release and keys under `TN_TEST_TMP`: the usage refusals, an offline move and its
re-run, `--check`, a bad signature, a key that is not in the keyring, an extra `SHA256SUMS`
line, a release with no x86_64 tarball, a missing release, a `gh` stand-in for the draft, the
missing run, the unfinished run, the failed run and the missing `verify-release` job, and the
https path through a `curl` stand-in. Every case leaves the real `lib/common.sh` unchanged.

## New keys, flags and exit codes

- `setup-backup.sh`: 0 done, 1 refused (nothing changed), 2 a step failed, 3 installed but the
  first backup failed (see `status`). `status` exits 0 when backups are on and healthy, 1 when
  they are off or unhealthy.
- The backup run (`/usr/local/libexec/telcoin/tn-key-backup run`, logged to the journal): 0
  uploaded or unchanged, 1 refused (nothing uploaded), 2 failed.
- `tools/pin-p2p-allow.sh` (maintainer tooling): 0 ok, 1 refused, 2 the check could not run.

## Left open

- age, rclone and systemd together on a real host, and live write-only uploads to S3 (with
  Object Lock and KMS), Google Cloud Storage and Azure Blob Storage, are not yet verified.
- `setup-node.sh` and `setup-gateway.sh` do not offer backups yet; the deployment templates,
  the heartbeat and `check-node.sh` do not report on them yet.
