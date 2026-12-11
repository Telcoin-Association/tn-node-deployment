<!-- DRAFT: customer-facing text; needs human review before merge. -->
# Encrypted key backups

`setup-backup.sh` makes a host back up its own keys to storage you own. The host encrypts the keys itself, to public keys you choose, and uploads only the encrypted archive. After you turn it on once, it runs by itself.

- **Only you can decrypt an archive.** You list the public keys (the recipients). There is no default recipient. The Telcoin Association is not a recipient and cannot decrypt your archives.
- **The host can only add files.** It uploads with its own identity (an AWS instance role, a Google Cloud service account, an Azure managed identity) or, outside those clouds, a key you store on the host. That identity needs no read, list or delete permission. Give it write access to its own folder and nothing more.
- **The BLS passphrase is never in an archive.** Keep it where you keep it today, away from the archives (OPERATOR.md sections 2.5 and 4.12).

## Do I need to do anything?

Yes, once per host:

1. Make the recipients (section 3).
2. Create the storage and give the host an identity that can write to it (section 4). `bash setup-backup.sh detect` on the host tells you where the host runs, which identity it has, a destination template and the part of this guide with the permissions.
3. Run `sudo bash setup-backup.sh enable ...` on the host (section 5).

After that it is automatic. `setup-node.sh`, `setup-gateway.sh`, the deployment template in this repository (`aws/node.yaml`) and the OpenTofu roots (`opentofu/`) do not set up key backups yet, so a new host has no key backup until you run `enable` on it.

When `update-scripts.sh` updates `lib/backup.sh` or `lib/tn-key-backup.sh` on a host with backups on, it says so and prints the `setup-backup.sh enable` command (it never runs it): run `enable` again with the same options (they are in `/etc/telcoin/backup/backup.env`) so the host runs the new runner, age and rclone. Until you do, the host runs the old ones, and after a new runner `status` shows the version that made the last run beside this checkout's (section 6).

## 1. What is backed up, and what is not

| Role | In the archive | The run refuses when |
|---|---|---|
| `validator`, `observer` | `<data dir>/node-keys/` and `<data dir>/node-info.yaml` | `node-keys/bls.key` exists (a cleartext BLS key), `node-keys/bls.kw` is missing, or `node-keys/` holds anything that is not a regular file or directory |
| `gateway` | `/etc/telcoin/gateway/` and, with the Caddy front, Caddy's data dir `/var/lib/caddy/.local/share/caddy` (TLS keys and the ACME account key) | `/etc/telcoin/gateway/gateway.meta` is missing |

Not in any archive:

- **The BLS passphrase.** The validator's BLS key is stored wrapped (`node-keys/bls.kw`); the passphrase unwraps it. The backup unit cannot read the passphrase files, and the passphrase is removed from its environment. Keep the passphrase offline, apart from the archives and apart from the recipients' private keys: an archive alone, or an archive and one recipient key, is then still not a working validator key.
- The chain data, the node's configuration and the scripts. A new host gets those from setup.
- Disk snapshots and machine images. They are copies of the keys too; OPERATOR.md section 4.12 covers them.

A host backs up one role. A refused run uploads nothing.

Each upload is two files: `<node>-<role>-<UTC time>-<random>.tar.gz.age` and its `.sha256`.

## 2. How it runs

`enable` installs a runner and three systemd units:

- `telcoin-key-backup.path` starts a backup when a watched file changes: `node-keys/` and `node-info.yaml` (or the gateway directory), the recipients and the backup settings.
- `telcoin-key-backup.timer` starts one every day, at a random time in the hour after midnight, and at the next boot when the host was off then.
- `telcoin-key-backup.service` is the backup itself. It runs as root, because the keys are readable only by the node's account, with a read-only view of the system and no capability but reading files.

Each run:

1. checks the settings, the recipients and the role's files;
2. compares a hash of the files, the recipients, the destination, the S3 Object Lock settings and `/etc/telcoin/backup/rclone.conf` (when it exists) with the last upload, and stops (`unchanged`) when nothing changed and the last upload is less than 30 days old (less than half of `--s3-object-lock-retain-days`, at least 1 day, when that is shorter);
3. packs the files with `tar` and encrypts them with `age` to every recipient, on the host, in a private temporary directory;
4. checks the archive's age header (exactly one stanza per recipient, of the recipients' kind) and writes its `.sha256`;
5. uploads both files with `rclone copyto` and the flags that skip every read, list and head request.

age and rclone are pinned: `enable` downloads age v1.4.0 and rclone v1.76.0 from their GitHub releases into a private directory under `/usr/local/lib/telcoin/backup` (not `/tmp`, removed when `enable` ends) and installs them only when each archive's sha256 matches the value in `lib/backup.sh`. The backup run uses only those installed copies, never an age or rclone on `PATH`: when either is missing or does not run, the run fails (exit 2) and says to run `enable` again.

Because the runs never read the destination, the upload every 30 days is what puts an archive back into a store that lost it (emptied, recreated, or cleared by a lifecycle rule). With a per-archive Object Lock of 3 days or more it locks a new archive before the last one's retention ends, as long as the host is up and the daily runs succeed: the timer starts the run that finds the period of step 2 over up to about a day and an hour after that period ends. With a lock of 1 or 2 days the period is one day, and for up to about a day and an hour (1 day) or an hour (2 days) no archive is locked, so give `--s3-object-lock-retain-days` 3 or more.

The runs never ask a cloud metadata service anything themselves; only rclone does, to sign in with the host's identity. `detect` and `enable` ask the metadata service where the host runs, and never choose a destination for you.

## 3. Make the recipients

A recipient is an age public key. Use post-quantum keys (`age1pq1...`, what `age-keygen` makes in age 1.4): a future quantum computer could open an archive encrypted to X25519 keys (`age1...`) by anyone who kept a copy of it and knows a public key, and post-quantum keys are built to resist that. X25519 keys still work, but one list cannot mix the two kinds: age refuses, and so does the node. Use at least two (the default minimum is 2), held by different people, and keep at least one offline.

On a computer that is not the node, with age 1.4, for each key holder:

```bash
age-keygen -o key-holder-1.key      # prints "Public key: age1pq1..."
age-keygen -y key-holder-1.key      # prints the public key again later
```

Keep each private key file (`key-holder-1.key`) offline: on an encrypted USB stick in a safe, or printed on paper in a safe. Never send a private key to anyone, the Telcoin Association included; nobody needs it but the person who decrypts. Only the public keys go to the node:

```text
# recipients.txt: one public key per line; lines starting with # are comments
# key holder 1
age1pq1...
# key holder 2
age1pq1...
```

Comments go on their own line. A post-quantum key is 1,959 characters long and stays on one line. Plugin recipients (`age1<name>1...`) and ssh keys are refused: the node would need the plugin, or would not be using a native age key.

Before you rely on the backups, have each key holder decrypt one archive (section 7).

## 4. Choose and set up the storage

Run this on the host (it needs no root and changes nothing):

```bash
bash setup-backup.sh detect
```

```text
Environment:  aws (the EC2 instance metadata service answered)
Identity:     instance role <role-name>
Destination:  :s3,env_auth,provider=AWS,region=<region>:<bucket>/<node-name>
Permissions:  docs/key-backup.md, "AWS"
```

`detect` asks only the link-local metadata address (`169.254.169.254`), with a 1 second connect and 2 second total timeout per request:

- AWS: an IMDSv2 token, then the instance role's name. It never asks for the role's credentials, and the token is never shown.
- Google Cloud: the VM's service account and its access scopes.
- Azure: whether the Azure Instance Metadata Service answers. Azure has no documented way to see a managed identity without requesting an access token, so `detect` does not check the identity there: check the VM's Identity page.
- None of them: a server room or another cloud.

It exits 1 when it sees a problem (no instance role, no service account, access scopes that cannot write to Cloud Storage) and prints it on a `Problem:` line.

Whatever the storage, turn on retention (Object Lock, a retention policy or immutability), so that an archive cannot be deleted or replaced before its retention ends, by the host or by anyone else. Set the retention longer than the time you might need to notice a lost key, for example a year.

The destination is an rclone path. Each file goes to `<destination>/<file>`. With `env_auth`, rclone signs in with the host's own identity, so no credential is stored on the host. Never put a credential in `--destination`: `enable` and the backup run refuse every option that rclone marks as a password or as sensitive, such as `pass`, `bearer_token`, `client_id` and `tenant_id`. `account`, `sse_kms_key_id`, `host`, `user` and `url` are allowed: they are identifiers, not secrets. A store that needs a credential goes through a remote in `/etc/telcoin/backup/rclone.conf` ("Server room or another cloud" below).

On a host built with `opentofu/`, the option `node_keys_backup` (`enabled = true`) creates a store for the `telcoin-keys.tgz` archive that you upload from your workstation (opentofu/README.md, "Upload the archive to the backup store"). It makes no backup by itself and gives the host's own identity no access to the store, so it is not a destination for `enable`: set up the storage and the host's identity for these backups as below.

The permission lists below follow the providers' current documentation; they have not yet been tested end to end against live accounts (section 12). Check them on one host before you roll them out.

### AWS

Destination: `:s3,env_auth,provider=AWS,region=<region>:<bucket>/<node-name>`

1. Create an S3 bucket with Object Lock turned on (this also turns on versioning) and Block Public Access on. Choose its encryption: SSE-S3, or SSE-KMS with a KMS key.
2. Set a default retention on the bucket (Object Lock, mode `GOVERNANCE` or `COMPLIANCE`, for example 365 days). In `COMPLIANCE` mode nobody, the account's root user included, can delete a retained archive before its retention ends; in `GOVERNANCE` mode a user with `s3:BypassGovernanceRetention` can. Instead of a default retention you can pass `--s3-object-lock-mode` and `--s3-object-lock-retain-days` to `enable`; the host then needs `s3:PutObjectRetention` too.
3. Create an IAM role for EC2 with this policy, one prefix per host, and attach it to the instance as an instance profile (this works on a running instance):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "UploadOnly",
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:PutObjectRetention"],
      "Resource": "arn:aws:s3:::<bucket>/example-validator-1/*"
    },
    {
      "Sid": "EncryptWithTheBucketKey",
      "Effect": "Allow",
      "Action": ["kms:GenerateDataKey", "kms:Decrypt"],
      "Resource": "arn:aws:kms:<region>:<account-id>:key/<key-id>",
      "Condition": { "StringEquals": { "kms:ViaService": "s3.<region>.amazonaws.com" } }
    }
  ]
}
```

Leave out the second statement with SSE-S3, and `s3:PutObjectRetention` when you use only the bucket's default retention. AWS documents `kms:GenerateDataKey` for an encrypted upload and `kms:Decrypt` for a multipart one; without `s3:GetObject` neither lets the host read an archive. Do not add `s3:GetObject`, `s3:ListBucket`, `s3:DeleteObject` or any bucket-level action.

The host must reach IMDSv2 (`HttpTokens` set to required is fine).

### Google Cloud

Destination: `:gcs,env_auth,bucket_policy_only=true:<bucket>/<node-name>`

1. Create a bucket with uniform bucket-level access (rclone needs `bucket_policy_only=true` for it) and a retention policy, for example 365 days. Locking the retention policy makes it permanent: it can then not be shortened or removed.
2. Create a service account for the host and give it Storage Object Creator (`roles/storage.objectCreator`: create objects, but not read, delete or replace them) on the bucket, limited to the host's prefix by an IAM condition:

```bash
gcloud storage buckets add-iam-policy-binding gs://<bucket> \
  --member='serviceAccount:<service-account-email>' \
  --role='roles/storage.objectCreator' \
  --condition='expression=resource.name.startsWith("projects/_/buckets/<bucket>/objects/example-validator-1/"),title=example-validator-1-uploads-only'
```

3. Attach the service account to the VM with an access scope that allows Cloud Storage writes: `cloud-platform` (Google's recommendation, with IAM doing the limiting) or `devstorage.read_write`. The default scopes allow only Cloud Storage reads. Changing a VM's service account or scopes needs the VM stopped, so plan the downtime:

```bash
gcloud compute instances stop <vm-name> --zone=<zone>
gcloud compute instances set-service-account <vm-name> --zone=<zone> \
  --service-account='<service-account-email>' --scopes=cloud-platform
gcloud compute instances start <vm-name> --zone=<zone>
```

The new service account replaces the old one, so give it the other roles the VM needs (for example, writing logs and metrics).

### Azure

Destination: `:azureblob,env_auth,account=<storage-account>:<container>/<node-name>`

1. Create a storage account and a container, and an immutability policy: a time-based retention policy on the container, or version-level immutability (which needs blob versioning on the account). A locked policy can be extended but not shortened or removed.
2. Turn on a system-assigned managed identity on the VM, or attach one user-assigned identity. With more than one user-assigned identity, rclone needs `use_msi` and the identity's client ID instead of `env_auth`: put that remote in `rclone.conf` (see "Server room or another cloud").
3. No built-in blob role is write-only (Storage Blob Data Contributor can also read and delete), so create a custom role that can only create blobs:

```json
{
  "Name": "Key backup writer",
  "IsCustom": true,
  "Description": "Create blobs. No read, list or delete.",
  "Actions": [],
  "NotActions": [],
  "DataActions": [
    "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
    "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action"
  ],
  "NotDataActions": [],
  "AssignableScopes": ["/subscriptions/<subscription-id>/resourceGroups/<resource-group>"]
}
```

4. Assign it to the VM's identity on the host's own container:

```bash
az role definition create --role-definition @key-backup-writer.json
az role assignment create --assignee-object-id <principal-id> --assignee-principal-type ServicePrincipal \
  --role 'Key backup writer' \
  --scope '/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.Storage/storageAccounts/<storage-account>/blobServices/default/containers/<container>'
```

Use one container per host, so that one host cannot write into another host's folder.

### Server room or another cloud

Recommended: an S3-compatible store with Object Lock (MinIO, for example, or another provider's object storage with Object Lock) and an access key that can only write.

1. Create a bucket with Object Lock and a default retention. With MinIO: `mc mb --with-lock <alias>/<bucket>` and `mc retention set --default COMPLIANCE 365d <alias>/<bucket>` (check the syntax against your `mc` version).
2. Create a user or access key with only this policy:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:PutObjectRetention"],
      "Resource": ["arn:aws:s3:::<bucket>/example-validator-1/*"]
    }
  ]
}
```

3. On the host, write the remote to `/etc/telcoin/backup/rclone.conf`, owned by root with mode 0600 (`enable` neither writes nor removes it):

```ini
[backup-store]
type = s3
provider = Minio
endpoint = https://<store-host>:9000
access_key_id = <write-only access key ID>
secret_access_key = <its secret key>
```

```bash
sudo install -d -m 0755 /etc/telcoin/backup
sudo install -m 0600 -o root -g root backup-store.conf /etc/telcoin/backup/rclone.conf
shred -u backup-store.conf
```

Then use `--destination backup-store:<bucket>/example-validator-1`.

Also allowed, with a warning from `enable` and `status`: a local path or mounted share (`/mnt/backups/example-validator-1`), SFTP, SMB, FTP or WebDAV. The host can usually read and delete those files, so whoever takes over the host can also delete its backups.

For a local path (`/mnt/backups/example-validator-1` or `:local:/mnt/backups/example-validator-1`), `enable` makes the directory when it is missing (root, 0700) and lets the backup service write there and nowhere else. It refuses a path under `/tmp` or `/var/tmp` (the service gets its own empty copies of those, removed after each run), under `/home`, `/root` or `/run/user` (the service cannot see them), `/` itself, and a path that is not absolute or holds `.` or `..`. It also refuses a path in a directory that belongs to the node scripts, because `remove-node.sh` or `disable` removes it or files in it: the backup's own `/var/lib/telcoin-key-backup` and `/usr/local/lib/telcoin/backup`; the node's data dir, `/var/lib/telcoin` and the one you give with `--data-dir`; `/etc/telcoin`, `/usr/local/libexec/telcoin`, `/opt/telcoin`, `/opt/telcoin-source`, `/var/log/telcoin`, `/var/backups/telcoin`, `/var/lib/telcoin-staging`, `/var/lib/tn-build`, `/var/lib/telcoin-p2p-allow`, `/var/lib/telcoin-p2p-committee`, `/var/lib/private/telcoin-heartbeat` and `/var/lib/telcoin-heartbeat`; the observability and VPN add-ons' `/var/lib/telcoin-alloy` and `/etc/wgvpn`; and the Node Manager UI's `/opt/telcoin-ui`, `/opt/telcoin-ui-venv`, `/opt/telcoin-ui-update`, `/etc/telcoin-ui` and `/var/lib/telcoin-ui`. A directory next to one of them, such as `/var/backups/telcoin2`, is fine. Each check applies to the path as written and to the path the file system resolves it to, so a symlink cannot lead around one, a symlink to `/` included. A path that cannot be resolved (a broken symlink or a file in the way) is refused too, and so is any path while one of the directories above cannot be resolved; the refusal names that directory. A share must be mounted when the backup runs: when the directory is missing, the run fails and `status` shows the error. `enable` also refuses a remote in `rclone.conf` of `type = local`, or of `type = alias` for a local path: put the path itself in `--destination`.

Any other rclone backend works through a remote in `rclone.conf`; whether its key can be limited to writing depends on the provider. rclone runs with `--no-check-dest`, `--s3-no-check-bucket`, `--s3-no-head`, `--gcs-no-check-bucket` and `--azureblob-no-check-container`, so it does not need to read, list or create the bucket.

## 5. Turn backups on

Run as root on the host, with the recipients file from section 3:

```bash
sudo bash setup-backup.sh enable --role validator --node-name example-validator-1 \
  --destination ':s3,env_auth,provider=AWS,region=<region>:<bucket>/example-validator-1' \
  --recipients-file recipients.txt --yes
```

Options:

- `--role validator|observer|gateway`, `--node-name NAME`, `--destination PATH`, `--recipients-file FILE` (all required with `--yes`).
- `--data-dir DIR`: the node's data directory (default `/var/lib/telcoin`).
- `--min-recipients N`: refuse a recipients file with fewer keys (default 2).
- `--s3-object-lock-mode GOVERNANCE|COMPLIANCE --s3-object-lock-retain-days DAYS`: per-archive Object Lock on S3. Only with an `:s3` destination or a remote of `type = s3` in `/etc/telcoin/backup/rclone.conf` (write it before `enable`); other storage would ignore them, so `enable` and the backup run refuse them there.
- `--yes`: no confirmation (needed without a terminal).

At a terminal and without `--destination`, `enable` shows what `detect` found, with the template, and asks for the destination. With `--yes`, `--destination` is required; `enable` never picks one.

When the destination signs in with the host's identity (`env_auth` on S3 with AWS, Google Cloud Storage or Azure Blob) and the host is not on that cloud or has no usable identity, `enable` prints a warning and goes on; the first backup run then fails and says why.

`enable` installs age, rclone, the runner and the units, and runs the first backup. Before it writes the settings, it checks every recipient with the pinned age and refuses a key that age refuses (a typo), with the line number (exit 1). The first run uploads a new archive even when nothing changed. Running `enable` again with the same options changes no setting, uploads a new archive and repairs a damaged install: run it that way to put an archive into a store you moved behind the same remote or that lost its archives. Running it with new options (a new destination or recipients file) updates the settings and starts a new backup.

## 6. Status and monitoring

```bash
bash setup-backup.sh status
```

```text
Key backup: on
  role:          validator
  node:          example-validator-1
  destination:   :s3,env_auth,provider=AWS,region=<region>:<bucket>/example-validator-1
  recipients:    2 (minimum 2)
  path unit:     active
  timer:         active
  last result:   unchanged
  last run:      2026-01-02 03:12:09 UTC
  last upload:   2026-01-01 18:40:51 UTC
  last archive:  example-validator-1-validator-20260101T184051Z-0123456789ab.tar.gz.age
  last error:    none
  runner:        1.2.0
```

`runner` is the version of the runner that made the last run (`no run yet` before the first). After `update-scripts.sh` brought a new runner, it reads `runner:        1.1.0 (this checkout has 1.2.0)`, and the next line says to run `setup-backup.sh enable` again with the same options to install it. That line does not change the exit status.

`status` exits 0 when backups are on, both units are active and the last run uploaded or found nothing changed, and 1 otherwise. To back up now: `sudo bash setup-backup.sh run` (it uploads when something changed or the last upload is 30 days old, or half of `--s3-object-lock-retain-days` when that is shorter).

For monitoring:

- A failed or refused run leaves `telcoin-key-backup.service` in the failed state, which `systemctl --failed` and systemd-aware monitoring see.
- The log: `journalctl -u telcoin-key-backup.service`.
- `/var/lib/telcoin-key-backup/status` (world-readable `key=value` lines): `version` (the runner's), `result`, `last_run`, `last_ok`, `last_upload`, `last_archive`, `last_error`. Alert when `last_ok` is more than two days old, or `last_upload` more than 32 days old (the 30 day upload plus two days).
- `check-node.sh` does not report key backups yet.

Look at the bucket now and then too: a new pair of files after each key or recipient change and at least every 30 days, and none missing.

## 7. Restore

Restore only after the old host is gone and cannot start again: two hosts that run one BLS key sign conflicting votes (OPERATOR.md section 4.12).

On a computer that holds a recipient's private key, not on a node:

1. Download the newest archive and its `.sha256` with a reader identity (an administrator, not the host).
2. Check and decrypt it with age 1.4.0, the version the backup installs (`lib/backup.sh` holds the SHA256 of its Linux archives) and the one these steps were run with:

```bash
sha256sum -c example-validator-1-validator-...tar.gz.age.sha256
age -d -i key-holder-1.key -o keys.tar.gz example-validator-1-validator-...tar.gz.age
tar -tzf keys.tar.gz            # node-keys/... and node-info.yaml
```

An older age, such as 1.2.1, stops with `unknown identity type` on a post-quantum key (`AGE-SECRET-KEY-PQ-1...`).

3. Copy `keys.tar.gz` to the new host over a private channel (`scp`). It has the same layout as the archive of OPERATOR.md section 2.5: follow section 4.12 "Restore" with `keys.tar.gz` in place of `telcoin-keys.tgz`, and supply the BLS passphrase from where you keep it.
4. Delete the decrypted copy from every computer that held it: `shred -u keys.tar.gz`.

A gateway archive holds paths from `/` (`etc/telcoin/gateway/...`, `var/lib/caddy/...`): restore it with `sudo tar -C / -xzf keys.tar.gz` before you set up the gateway again. The archive keeps the numeric owners of the old host. The files under `/etc/telcoin/gateway` belong to root on every host, but Caddy runs as the user `caddy`, whose id can differ on the new host. Once Caddy is installed there, give its data dir back to it and restart it:

```bash
sudo chown -R caddy:caddy /var/lib/caddy/.local/share/caddy
sudo systemctl restart caddy
```

Practise this on one archive every few months, so that each key holder knows the steps and each key still works.

## 8. Change the recipients

1. Make the new keys (section 3) and write the new recipients file.
2. Run `enable` again with the same options and the new `--recipients-file`. The next backup is encrypted to the new list; `status` shows the count.
3. Older archives stay encrypted to the old keys. Keep each old private key until every archive encrypted to it has passed its retention.

When a private key is lost or exposed, replace it at once. An exposed key still opens the older archives it was a recipient of, and retention keeps those archives: that is one reason the BLS passphrase must never be stored with a recipient key.

## 9. Turn backups off

```bash
sudo bash setup-backup.sh disable --yes
```

This removes the units, the runner, age, rclone, the settings and the state. It does not touch uploaded archives or your `rclone.conf`.

`disable` never deletes archives. In `/var/lib/telcoin-key-backup` and `/usr/local/lib/telcoin/backup` it removes only the files the backup put there (age, rclone, their pins, the last run's `status` and `uploaded`, and what a cut-short download or write left behind), follows no symlink, and then removes each directory when nothing else is left in it. A directory that still holds anything else stays: `disable` warns once for it and exits 0. When `backup.env` records a local destination inside that directory and the destination is there (possible on a host that turned backups on before `enable` refused it), the warning is `<dir> stays: it holds the backup destination <destination>, and removing it would delete the archives there. Move the archives out of it, then remove <dir> yourself.` Otherwise it names up to three of the files: `<dir> stays: it holds files setup-backup.sh did not install there (<files>). Move them out of it, then remove <dir> yourself.` The last line names what went and which directory stays. Running `disable` again is safe: it removes nothing more, says `The units, the runner, age, rclone, the config and the state were removed already.` and warns again for each directory that is still there.

`remove-node.sh` turns backups off the same way when it removes the keys they read (once you type `DELETE` in its menu, with `--json --scope keys`, and in its leftover removal), before the keys go, also while another node unit remains (OPERATOR.md section 4.7). It keeps a directory that holds anything besides the backup's own files, archives included, as `disable` does, with the same warning (a `warn` event with `--json`). A `gateway`-role backup goes before the worker gateway it reads. When you keep the keys (Enter at the `DELETE` prompt, `--scope service` or `--scope data`), the backup stays on and goes on backing them up, and the run prints `sudo bash setup-backup.sh disable --yes` for when you want it off. When it deletes the keys, it removes `/etc/telcoin`, and `rclone.conf` with it. A backup of another node's data dir stays on; when that removal deletes `/etc/telcoin`, the backup's settings go with it, and the run prints `sudo bash setup-backup.sh enable ... --yes` to set it up again with the options it had. Without `setup-backup.sh` beside `remove-node.sh`, or when the removal of the backup ends early, the backup may stay on and the run prints `sudo bash setup-backup.sh disable --yes`.

## 10. Exit codes and troubleshooting

`setup-backup.sh`:

| Code | Meaning |
|---|---|
| 0 | done (`status`: on and healthy; `detect`: no problem seen) |
| 1 | refused, nothing changed (`status`: off or unhealthy; `detect`: a problem, such as no identity; `enable` with a recipient that age refuses: age and rclone may have been installed, nothing else) |
| 2 | a step failed, or the libraries are missing; the message says what is left |
| 3 | installed, but the first backup run failed: see `status` |

The backup run (`/usr/local/libexec/telcoin/tn-key-backup run`, logged to the journal): 0 uploaded or unchanged, 1 refused (nothing uploaded), 2 failed.

| What you see | What to do |
|---|---|
| A refusal that names the minimum | The recipients file has fewer keys than `--min-recipients`. |
| A refusal that names `bls.key` | A cleartext BLS key is in `node-keys/`, and the backup will not upload it. See OPERATOR.md section 4.12. |
| An access-denied or forbidden error from rclone | The identity cannot write there: check the policy, the prefix in it, and on AWS the KMS key. On Google Cloud, also check the VM's scopes (`detect`). |
| An Object Lock or retention error on S3 | The bucket has no Object Lock, or the host lacks `s3:PutObjectRetention` while you use the `--s3-object-lock-*` options. |
| `detect` says `none` on a cloud VM | The metadata service is off or blocked (a firewall rule, or on AWS a hop limit of 1 inside a container). |
| `enable` warns about the identity | Fix what the warning names, then run `sudo bash setup-backup.sh run`. |
| A refusal that names a line of the recipients file and says age refuses it | That key has a typo (its checksum does not match). Copy it again from the key holder's `age-keygen -y` output, then run `enable` again. `enable` exits 1; it may have installed age and rclone, and changed nothing else. |
| A refusal that says a local `DESTINATION` is under `/tmp` or `/var/tmp`, under `/home`, `/root` or `/run/user`, is `/`, or is not an absolute path without `.` or `..` parts | The backup service cannot write there (section 4, "Server room or another cloud"). Use a directory such as `/mnt/backups/<node>`. `enable` exits 1 and changes nothing. |
| A refusal that says a local `DESTINATION` would put the archives in a directory that belongs to the node scripts, resolves to a path under `/tmp`, `/var/tmp`, `/home`, `/root` or `/run/user` or to `/`, or cannot be resolved or checked | `remove-node.sh` or `setup-backup.sh disable` removes that directory or files in it, a symlink leads where the service cannot write, or a directory of the node scripts that the refusal names cannot be resolved (fix or remove the broken symlink there). Use a directory such as `/mnt/backups/<node>`, outside the directories section 4 lists. `enable` exits 1 and changes nothing. |
| `disable` warns `<dir> stays: it holds the backup destination ...` or `<dir> stays: it holds files setup-backup.sh did not install there (...)` | The directory holds files `disable` does not remove: the archives of a destination inside it (a host set up before `enable` refused that) or files put there by hand. `disable` exits 0, removed the backup's own files and kept the directory. Move the files out, then remove the directory yourself (section 9). |
| A refusal that says `DESTINATION` names a remote in `rclone.conf` that writes to a local path | Give the path itself as `--destination`. `enable` exits 1 and changes nothing. |
| `the destination directory <dir> could not be made; nothing else was changed` | `enable` (exit 2) makes a missing local destination as root, 0700, only under directories that belong to root and that only root can write (a `Refusing` line names the one that does not). Fix that directory, or make the destination directory yourself, then run `enable` again. |
| A failed run with a local path as the destination | The share is not mounted, or the directory was removed: the backup service may write only into that directory and cannot make it. Mount the share; when the directory was removed, run `enable` again with the same options to make it. Then run `sudo bash setup-backup.sh run`. |
| `last result: unchanged` | Normal: nothing changed. The daily run still checks, and `last run` moves. Every 30 days (or half of `--s3-object-lock-retain-days` when that is shorter) it uploads a new archive even when nothing changed, and `last upload` moves. |
| `last upload` more than 32 days old | The upload every 30 days failed or did not run: see `last error` and `journalctl -u telcoin-key-backup.service`. |
| A refusal that says `DESTINATION carries a credential or an account detail` | The destination holds the option the message names. Move the store into a remote in `/etc/telcoin/backup/rclone.conf` (section 4, "Server room or another cloud") and run `enable` again with the remote's name as `--destination`. `enable` exits 1 and changes nothing; a backup run with such a destination exits 1 and uploads nothing. |
| A refusal that says `S3_OBJECT_LOCK_MODE works only with an S3 destination` | The destination is not an `:s3` path or a remote of `type = s3`. Run `enable` again without `--s3-object-lock-mode` and `--s3-object-lock-retain-days`, and turn on the storage's own retention. `enable` exits 1 and changes nothing; a backup run exits 1 and uploads nothing. |
| `last error: the pinned age or rclone executable is missing or unusable` | The backup run (exit 2) uses only the age and rclone that `enable` installed. Run `enable` again with the same options (they are in `/etc/telcoin/backup/backup.env`); it installs them again. |

## 11. What a compromised host can and cannot do

Someone who controls the host already has its keys, so these backups protect against losing the host, not against its own root user.

They can:

- read the keys on the host, as they could without backups;
- stop the backups, or change the recipients for future archives (watch for `status` changes and unexpected uploads);
- upload junk archives into the host's own folder, which costs storage;
- with a server-room destination that the host can delete from (a local path, SFTP and the like), delete its backups.

They cannot:

- decrypt any archive: the host holds only public keys;
- read, list, delete or replace archives in storage set up as in section 4: the identity can only create objects, and retention keeps every archive until it expires;
- write into another host's folder, when each host has its own prefix or container;
- get the BLS passphrase from an archive: it is never in one.

When you restore, check the archive you choose: its `.sha256`, that it decrypts, and that `node-info.yaml` names the node you expect.

## 12. Not yet verified

- The AWS, Google Cloud and Azure permission sets above have not been tested end to end with rclone v1.76.0 against live accounts.
- Azure: whether rclone's upload needs any data action beyond `blobs/write` and `blobs/add/action`.
- AWS: whether a single-part SSE-KMS upload needs `kms:Decrypt` (it is in the example because AWS lists it for multipart uploads).
- `detect` has been tested with stand-ins for the metadata services, not yet on live AWS, Google Cloud and Azure VMs.
