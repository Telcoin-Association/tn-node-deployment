# Shared Terragrunt configuration for every validator directory below this
# file. A validator directory includes it with
#
#   include "root" {
#     path = find_in_parent_folders("root.hcl")
#   }
#
# Nothing here holds a secret, and nothing here chooses a remote backend for
# you: unless a state.hcl exists in a parent folder, the state is a local
# terraform.tfstate in the validator directory, beside its terragrunt.hcl.

# OpenTofu is the supported binary. To run Terraform instead, set
# TG_TF_PATH=terraform in the environment (see the README of this directory
# for what Terraform users lose).
terraform_binary = "tofu"

terragrunt_version_constraint = ">= 1.2.3, < 2.0.0"

locals {
  # ---------------------------------------------------------------------------
  # Remote state, opt-in. state.hcl in any parent folder of the validator
  # directory sets two locals:
  #
  #   backend = "s3" | "gcs" | "azurerm"
  #   config  = { ... }   the backend's arguments, without the state key
  #
  # Terragrunt adds a state key that is unique per validator directory
  # (key, or prefix on gcs) unless config sets one. It creates no bucket or
  # container: they must exist already. See state.hcl.example in each example.
  # ---------------------------------------------------------------------------
  state_file = find_in_parent_folders("state.hcl", "")
  use_state  = local.state_file != ""
  state      = local.use_state ? read_terragrunt_config(local.state_file) : null

  state_key = "${path_relative_to_include()}/tofu.tfstate"
  default_backend_keys = {
    s3      = { key = local.state_key }
    gcs     = { prefix = path_relative_to_include() }
    azurerm = { key = local.state_key }
  }
  # Without state.hcl the backend is local and the state file sits in the
  # validator directory, not in its .terragrunt-cache: Terragrunt deletes and
  # rebuilds the cache (--source-update, or by hand), and a state in it would
  # go with it.
  local_state_path = "${get_terragrunt_dir()}/terraform.tfstate"

  backend = local.use_state ? local.state.locals.backend : "local"
  # An unsupported backend fails here: the lookup finds no key.
  backend_config = local.use_state ? merge(local.default_backend_keys[local.backend], local.state.locals.config) : { path = local.local_state_path }
  backend_body   = join("\n", [for k, v in local.backend_config : "    ${k} = ${jsonencode(v)}"])

  # ---------------------------------------------------------------------------
  # Client-side state and plan encryption, opt-in, OpenTofu only. An
  # encryption.hcl in any parent folder turns it on. It may set
  #
  #   locals { migrate_from_unencrypted = true }
  #
  # to read the state and plans you already have unencrypted (see the README).
  # The passphrase is read from the environment variable TN_STATE_PASSPHRASE,
  # at least 16 characters, and goes to OpenTofu only in the TF_ENCRYPTION
  # environment variable of the tofu process. It is never written to a file,
  # and a run without it stops.
  #
  # Terraform has no client-side encryption and fails on an encryption block,
  # so with TG_TF_PATH naming terraform nothing is generated and the state is
  # NOT encrypted, whatever encryption.hcl says. (A --tf-path flag instead of
  # the variable is not seen here.)
  # ---------------------------------------------------------------------------
  encryption_file = find_in_parent_folders("encryption.hcl", "")
  is_terraform    = strcontains(basename(get_env("TG_TF_PATH", "tofu")), "terraform")
  encrypt         = local.encryption_file != "" && !local.is_terraform
  migrate         = local.encrypt ? try(read_terragrunt_config(local.encryption_file).locals.migrate_from_unencrypted, false) : false

  # The whole configuration travels in TF_ENCRYPTION, in the form OpenTofu
  # documents for it; the generated encryption.tf adds only `enforced`.
  # jsonencode quotes the passphrase, and the replaces keep HCL from reading
  # a dollar-brace or percent-brace in it as a template.
  passphrase_hcl = local.encrypt ? replace(replace(jsonencode(get_env("TN_STATE_PASSPHRASE")), "$${", "$$${"), "%%{", "%%%{") : ""
  fallback_hcl   = local.migrate ? "fallback {\n    method = method.unencrypted.migrate\n  }\n" : ""
  encryption_hcl = <<-EOT
    key_provider "pbkdf2" "tn" {
      passphrase = ${local.passphrase_hcl}
    }
    method "aes_gcm" "tn" {
      keys = key_provider.pbkdf2.tn
    }
    ${local.migrate ? "method \"unencrypted\" \"migrate\" {}" : ""}
    state {
      method = method.aes_gcm.tn
      ${local.fallback_hcl}
    }
    plan {
      method = method.aes_gcm.tn
      ${local.fallback_hcl}
    }
  EOT
}

generate "backend" {
  path      = "backend.tf"
  if_exists = "overwrite_terragrunt"
  contents  = <<-EOT
    terraform {
      backend "${local.backend}" {
    ${local.backend_body}
      }
    }
  EOT
}

# Once the state and plans are encrypted, refuse to read or write them
# unencrypted. Omitted while migrating: `enforced` and the unencrypted
# fallback cannot be combined.
generate "encryption" {
  path      = "encryption.tf"
  if_exists = "overwrite_terragrunt"
  disable   = !local.encrypt || local.migrate
  # An encryption.tf left from an earlier run is removed.
  if_disabled = "remove"
  contents    = <<-EOT
    terraform {
      encryption {
        state {
          enforced = true
        }
        plan {
          enforced = true
        }
      }
    }
  EOT
}

terraform {
  # A validator directory's source is the whole opentofu/ tree, which
  # Terragrunt copies into the directory's .terragrunt-cache, files ignored by
  # git included, and then the directory's own files on top. A root applied
  # directly keeps its state, its variable files and perhaps a backend.tf
  # there; none of them is copied, so each validator plans against its own
  # state and its own inputs only. Inputs go in terragrunt.hcl, not in a
  # .tfvars file. The list must stay here: once this block exists, Terragrunt
  # ignores an exclude_from_copy in a validator's terragrunt.hcl.
  exclude_from_copy = [
    "**/*.tfstate",
    "**/*.tfstate.*",
    "**/*.tfvars",
    "**/*.tfvars.json",
    "**/backend.tf",
  ]

  extra_arguments "state_encryption" {
    commands = [
      "init", "validate", "plan", "apply", "destroy", "refresh", "import",
      "output", "show", "state", "console", "test", "taint", "untaint",
      "force-unlock", "providers", "graph",
    ]
    env_vars = local.encrypt ? { TF_ENCRYPTION = local.encryption_hcl } : {}
  }
}
