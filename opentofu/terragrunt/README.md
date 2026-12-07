# Terragrunt layer

[Terragrunt](https://terragrunt.gruntwork.io) runs the OpenTofu roots one validator at a time or many at once.
It is optional: you can apply a root directly, as [../README.md](../README.md) describes, and the roots never need it.
It earns its place when you run several validators, or want client-side state encryption.

Needs Terragrunt 1.2.3 or later (below 2.0) and OpenTofu 1.9 or later, both on your `PATH`.

## Layout

One directory per validator, each holding one `terragrunt.hcl` that includes `root.hcl`, names the root to apply as its `source`, and sets that root's inputs.

```
opentofu/terragrunt/
  root.hcl                 shared configuration
  examples/aws/            one validator on AWS: terragrunt.hcl, state.hcl.example
  examples/gcp/            one validator on Google Cloud
  examples/azure/          one validator on Azure
  examples/encryption.hcl.example
```

Copy an example directory to a new name inside your checkout, such as `opentofu/terragrunt/validator-1/`, and edit its `inputs`.
They are the variables of the root's `terraform.tfvars.example`, with the same placeholders.
Each validator directory has its own state and its own deployment: give each its own `name_prefix` (and on Google Cloud its own `project` or prefix) when they share an account.
Keep the directories inside the checkout: the `source` path starts at the repository root.

Terragrunt copies the whole `opentofu/` tree into each validator directory's `.terragrunt-cache`, then the directory's own files, and runs OpenTofu there.
`root.hcl` keeps state files, variable files (`*.tfvars`, `*.tfvars.json`) and `backend.tf` out of that copy: a root you also applied directly lends neither its state nor its `terraform.tfvars` to a validator here, and a variable file in a validator directory is not read.
Inputs come from `inputs` alone.

## Run

In one validator directory:

```bash
cd opentofu/terragrunt/validator-1
terragrunt plan
terragrunt apply
terragrunt output -raw next_steps
```

`terragrunt` passes the command to `tofu`, so everything in [../README.md](../README.md) after the apply works the same, with `terragrunt` in place of `tofu`.
For every validator below a folder, from that folder:

```bash
terragrunt run --all plan
terragrunt run --all apply
```

`run --all` applies the validators in parallel, so read each plan first.

## State

The roots have no backend block, so with nothing else the state of each validator is a local `terraform.tfstate`.
To keep it in a bucket instead, copy a cloud's `state.hcl.example` to `state.hcl` in any folder above your validator directories and edit it.
It sets `backend` to `s3`, `gcs` or `azurerm` and `config` to that backend's arguments.
`root.hcl` then generates a `backend.tf` for every validator below it, with a state key per directory.
The bucket or container must exist already, and Terragrunt creates none.
Deleting `state.hcl` removes the generated `backend.tf` on the next run but moves no state: it stays in the bucket until you copy it back with `terragrunt init -migrate-state`.
Adding `state.hcl` to a validator that already has local state works the other way: `terragrunt init -migrate-state` copies the local state into the bucket.

## State encryption

OpenTofu can encrypt the state and saved plans on your machine before they are stored.
The state holds nothing secret, so this is defence in depth, not a requirement.
It is off until you copy `examples/encryption.hcl.example` to `encryption.hcl` in a folder above your validator directories and export a passphrase of 16 characters or more:

```bash
export TN_STATE_PASSPHRASE='...'
```

`root.hcl` passes it to OpenTofu in the `TF_ENCRYPTION` environment variable (a `pbkdf2` key provider and an `aes_gcm` method, for the state and for plans) and generates an `encryption.tf` that refuses unencrypted state and plans.
The passphrase is never written to a file, and a run without it stops.
Keep it in a password manager apart from the repository: without it the state cannot be read.

For state you already have, set `migrate_from_unencrypted = true` in `encryption.hcl`, run one apply, then set it back to `false`.
While it is `true` OpenTofu reads unencrypted data through a `fallback` block and writes encrypted data; once it is `false` it refuses unencrypted data.

Encryption needs OpenTofu.
With `TG_TF_PATH=terraform` nothing is generated and the state is not encrypted, whatever `encryption.hcl` says.

## Using Terraform

`root.hcl` runs `tofu`.
Set `TG_TF_PATH=terraform` to run Terraform 1.9 or later instead.
You then lose what [../README.md](../README.md#using-terraform-instead) lists: client-side state encryption, the committed lock files and support.
