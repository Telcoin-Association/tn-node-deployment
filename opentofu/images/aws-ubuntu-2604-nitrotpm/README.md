# Ubuntu 26.04 AMI with NitroTPM

A [Packer](https://developer.hashicorp.com/packer) template that builds a private Ubuntu 26.04 LTS AMI with NitroTPM 2.0 in your own AWS account.

Canonical's AMIs report an empty `TpmSupport`, so an instance launched from one has no TPM, and a mainnet validator needs one: key generation seals the passphrase credential to the TPM (see [The TPM on AWS](../../README.md#the-tpm-on-aws)).
An AMI's TPM support is fixed when the AMI is registered, so this template uses the `amazon-ebssurrogate` builder, which registers the image itself with `tpm_support = "v2.0"`, `boot_mode = "uefi"` and `imds_support = "v2.0"`.

The build boots Canonical's current 26.04 AMI (from the public SSM parameter `/aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id`), upgrades it, installs the TPM libraries `systemd-creds` needs (`libtss2-esys`, `libtss2-rc0` and `libtss2-tcti-device0`, with their names resolved at build time; the build fails when one is missing), copies the root disk onto a second volume and registers that volume as the root of the new AMI.
The AMI stays private to your account: nothing here shares it, and nothing copies it to another Region.

## Build

You need Packer 1.14 or later, AWS credentials that may launch and terminate EC2 instances, create volumes, snapshots and AMIs, and read the public SSM parameter, and a default VPC in the Region (the builder uses it).
Build in the Region where you deploy; an AMI is regional.

```bash
cd opentofu/images/aws-ubuntu-2604-nitrotpm
packer init .
packer build -var region=eu-central-1 .
```

The last line names the new AMI, `tn-ubuntu-2604-<build time>-nitrotpm`.

| Variable | Default | What it sets |
|---|---|---|
| `region` | none, required | The Region where the image is built and lives. |
| `source_ami_ssm_parameter` | Canonical's 26.04 amd64 gp3 parameter | The public SSM parameter that holds the source AMI ID. |
| `instance_type` | `c7i.large` | The builder's type; any x86_64 Nitro type. |
| `root_volume_size_gib` | `8` | The root volume's size. It must equal Canonical's root volume; `provision.sh` fails the build when it does not. |
| `ami_name_prefix` | `tn-ubuntu-2604` | The start of the AMI name. |

The root snapshot follows your account's EBS settings: with EBS encryption by default on, it is encrypted with the default key.

## Validate it

An AMI that registers can still have no working TPM, so check one instance before you deploy from it.
These steps launch and delete one small instance.

1. Confirm the AMI reports TPM 2.0, UEFI and IMDSv2 (`<ami>` is the ID from the build):

   ```bash
   aws ec2 describe-images --region <region> --image-ids <ami> \
     --query 'Images[0].[TpmSupport,BootMode,ImdsSupport]'
   ```

   It prints `v2.0`, `uefi` and `v2.0`.

2. Launch it on a Nitro instance type that supports NitroTPM, such as `m7i.large`, with IMDSv2 required and an instance profile that lets you open a Session Manager shell.
3. In the shell, check the TPM and round-trip a disposable credential:

   ```bash
   . /etc/os-release && echo "$VERSION_ID"             # 26.04
   [ -c /dev/tpmrm0 ] && echo "TPM device present"
   systemd-creds has-tpm2                             # prints yes, exit status 0
   d=$(mktemp -d)
   printf %s "disposable-$$" | sudo systemd-creds encrypt --with-key=host+tpm2 --name=ami-check - "$d/cred"
   sudo systemd-creds decrypt --name=ami-check "$d/cred" -   # prints disposable-<pid>
   rm -rf "$d"
   ```

4. Terminate the instance.

If `has-tpm2` does not print `yes`, or the round trip fails, do not deploy from the image.

## Use it

Set `ami_id` to the AMI in the AWS root (`opentofu/aws`, or the validator directory of the Terragrunt layer).
The plan of a mainnet deployment then passes its TPM check.
The validator VM ignores a newer image once it exists, so a rebuilt AMI changes only deployments you create afterwards.
