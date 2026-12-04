# One validator on AWS. Copy this directory (inside your checkout) once per
# validator and edit inputs; they mirror ../../../aws/terraform.tfvars.example.
# Every value here is public: nothing in this deployment is secret, and the
# BLS passphrase never passes through it. Addresses below are documentation
# examples, not real hosts.

include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  # The // copies the whole opentofu/ tree, so first-boot/ and
  # modules/host-plan/ resolve next to aws/.
  source = "${get_repo_root()}/opentofu//aws"
}

inputs = {
  # Where both hosts run. The zone is given once and kept: the subnet and the
  # data volume cannot move. It must offer both hosts' instance types; a plan
  # that finds it does not names the zones that do.
  region            = "eu-central-1"
  availability_zone = "eu-central-1a"

  # testnet or mainnet.
  network = "testnet"

  # Starts every resource name, and tags them all as Deployment.
  name_prefix = "telcoin"

  # The validator's execution address (on mainnet its Safe), printed into the
  # key generation command.
  # validator_address = "0x0000000000000000000000000000000000000001"

  # The node release key generation installs: vX.Y.Z-adiri on testnet, vX.Y.Z
  # on mainnet, such as v1.0.0.
  # node_release_tag = "v0.18.0-adiri"

  # First apply: leave rpc_domain empty. Point an A record for your RPC name at
  # the gateway_public_ip output (or send tao_handoff to the Telcoin
  # Association), wait until it resolves, then set it and apply again: that
  # apply creates the worker gateway host.
  rpc_domain = ""

  # false builds a single node (an observer or an RPC node) with no gateway.
  # gateway_enabled = true

  # Shells go through Session Manager by default, with no port open. List IPv4
  # networks here to open TCP 22 of both hosts to them as well.
  admin_ssh_cidrs = []
  # admin_ssh_cidrs = ["198.51.100.7/32"]

  # The trusted hubs map, written to the validator at first boot. Leave empty to
  # copy it to the host yourself; next_steps names the path. It travels in the
  # instance user data, which holds 16 KiB gzipped, so a large map has to go by
  # hand. Terragrunt runs OpenTofu in a cache directory, so give the path from
  # this directory, as below, never a bare relative one.
  # trusted_nodes_file = "${get_terragrunt_dir()}/trusted-nodes.yaml"

  # Mainnet seals the passphrase credential to a TPM2. Either boot an image
  # registered with NitroTPM support (the AMI Telcoin provides for your
  # Region), or accept the host key alone.
  # ami_id       = "ami-0123456789abcdef0"
  # allow_no_tpm = true

  # Opt-in, off here: a bucket for the node-keys archive (the keys are a
  # secret; keep this off unless you want the archive stored in your account).
  # writers and readers are IAM ARNs; retention_days is how long a version is
  # kept.
  node_keys_backup = {
    enabled        = false
    writers        = []
    readers        = []
    retention_days = 365
    # writers = ["arn:aws:iam::111122223333:role/tn-keys-writer"]
  }

  # Opt-in, off here: scheduled snapshots of the data disk. A snapshot is a
  # copy of the node keys and the chain data, so it needs the same care as the
  # keys.
  data_disk_snapshots = {
    enabled           = false
    daily_retention   = 14
    monthly_retention = 12
  }

  # Null takes the per-network defaults: m7i.2xlarge on testnet, m7i.4xlarge on
  # mainnet (8 cores, 64 GiB: the recommended memory, twice the 32 GiB floor),
  # m7i.large for the worker gateway.
  # validator_instance_type = "m7i.4xlarge"
  # gateway_instance_type   = "m7i.large"

  # Null takes the per-network defaults, 500 GiB / 15000 IOPS / 300 MiB/s on
  # testnet and 2000 GiB / 20000 IOPS / 300 MiB/s on mainnet. The floors are
  # 350 GiB / 15000 IOPS / 240 MiB/s and 2000 GiB / 20000 IOPS / 300 MiB/s.
  # data_disk_size_gb    = 2000
  # data_disk_iops       = 20000
  # data_disk_throughput = 300

  # A KMS key of your own for every volume, instead of the AWS managed key.
  # disk_kms_key = "arn:aws:kms:eu-central-1:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab"

  # Ubuntu Server LTS: 26.04 (default) or 24.04.
  # ubuntu_version = "26.04"

  # The private network. The validator takes the subnet's 10th address and the
  # worker gateway its 20th.
  # vpc_cidr    = "10.42.0.0/16"
  # subnet_cidr = "10.42.1.0/24"

  # The worker gateway sends queries to the network's public RPC unless this
  # names another, and keeps this many submissions a second for
  # eth_sendRawTransaction (0 turns the reservation off).
  # redirect_queries_url           = ""
  # gateway_rate_limit_submissions = 300
}
