locals {
  re = {
    # 10/8, 172.16/12, 192.168/16 or 100.64/10, with a prefix at least the
    # range's own: setup-gateway.sh takes only a private --upstream.
    private_cidr = "^(10\\.[0-9.]+/([89]|[12][0-9]|3[0-2])|172\\.(1[6-9]|2[0-9]|3[01])\\.[0-9.]+/(1[2-9]|2[0-9]|3[0-2])|192\\.168\\.[0-9.]+/(1[6-9]|2[0-9]|3[0-2])|100\\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\\.[0-9.]+/(1[0-9]|2[0-9]|3[0-2]))$"
    ipv4_cidr    = "^[0-9]{1,3}(\\.[0-9]{1,3}){3}/[1-9][0-9]?$"
    # host-plan's rules, which are first boot's. A lowercase name of two labels
    # or more with a letter in the last (host_tld): no scheme, path or trailing
    # dot. A URL as fb_url_ok takes it, its port at most 65535 (url_port). A
    # release as fb_release_num reads it.
    host_name = "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$"
    host_tld  = "[a-z][a-z0-9-]*$"
    url       = "^https?://[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*(:[1-9][0-9]{0,4})?(/[A-Za-z0-9._/-]*)?$"
    url_port  = ":([0-9]+)(/|$)"
    release   = "^scripts-v(0|[1-9][0-9]{0,3})\\.(0|[1-9][0-9]{0,3})\\.(0|[1-9][0-9]{0,3})$"
  }

  # The storage minimums of the README's hardware table. The table is in GB
  # and MB/s; these are GiB and MiB/s, the larger units, so meeting them meets
  # the table.
  disk_floor = {
    testnet = { size = 350, iops = 15000, throughput = 240 }
    mainnet = { size = 2000, iops = 20000, throughput = 300 }
  }
  disk_default = {
    testnet = { size = 500, iops = 15000, throughput = 300 }
    mainnet = { size = 2000, iops = 20000, throughput = 300 }
  }
}

# --- Where -------------------------------------------------------------------

variable "project" {
  description = "The Google Cloud project ID the hosts are created in."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project))
    error_message = "project must be a Google Cloud project ID: 6 to 30 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "region" {
  description = "The region of the network, the subnet and the static addresses."
  type        = string
  default     = "us-central1"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z]+(-[a-z]+)+[0-9]+$", var.region))
    error_message = "region must be a Compute Engine region such as us-central1 or europe-west4."
  }
}

variable "zone" {
  description = "The zone both hosts and the data disk are created in. Unset means <region>-a. It must offer the validator's machine type and Hyperdisk Balanced."
  type        = string
  default     = null

  validation {
    condition     = var.zone == null || (can(regex("^[a-z]+(-[a-z]+)+[0-9]+-[a-z]$", var.zone)) && startswith(coalesce(var.zone, "-"), "${var.region}-"))
    error_message = "zone must be a zone of region, such as us-central1-a when region is us-central1."
  }
}

# --- What --------------------------------------------------------------------

variable "network" {
  description = "testnet or mainnet."
  type        = string
  default     = "testnet"
  nullable    = false

  validation {
    condition     = contains(["testnet", "mainnet"], var.network)
    error_message = "network must be testnet or mainnet."
  }
}

variable "name_prefix" {
  description = "Starts the name of every resource, and labels them all as deployment."
  type        = string
  default     = "telcoin"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name_prefix))
    error_message = "name_prefix must be a lowercase letter followed by 1 to 20 lowercase letters, digits or -."
  }
}

variable "gateway_enabled" {
  description = "Build a worker-gateway host beside the validator. False builds a single node (an observer or an RPC node) with no gateway resources at all."
  type        = bool
  default     = true
  nullable    = false
}

variable "rpc_domain" {
  description = "The public RPC name the worker gateway serves. Empty on the first apply; set it once its A record points at gateway_public_ip and apply again to create the gateway host."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.rpc_domain == "" || (length(var.rpc_domain) <= 253 && can(regex(local.re.host_name, var.rpc_domain)) && can(regex(local.re.host_tld, var.rpc_domain)))
    error_message = "rpc_domain must be empty or a lowercase host name of at most 253 characters, such as rpc.example.org: two labels or more of letters, digits and inner dashes, with a letter in the last (rpc.example.xn--p1ai is one). No scheme, no path, no trailing dot, no IP address."
  }

  validation {
    condition     = var.rpc_domain == "" || var.gateway_enabled
    error_message = "rpc_domain names the worker gateway's site, and gateway_enabled = false builds no gateway: leave rpc_domain empty."
  }
}

# --- Admin access ------------------------------------------------------------

variable "admin_ssh_cidrs" {
  description = "IPv4 networks that may reach TCP 22 of both hosts, such as [\"198.51.100.7/32\"], each /8 or narrower: SSH from anywhere is not offered. Empty (the default) opens no public SSH port: admins come in through IAP."
  type        = list(string)
  default     = []
  nullable    = false

  # The network has no IPv6, and a firewall rule takes only a network address,
  # so 198.51.100.7/24 is refused rather than widened silently. The prefix is
  # /8 or narrower and the address never 0.0.0.0, as first boot and
  # firewall-setup.sh take an SSH source.
  validation {
    condition     = alltrue([for c in var.admin_ssh_cidrs : can(regex(local.re.ipv4_cidr, c)) && try(cidrhost(c, 0) == split("/", c)[0] && tonumber(split("/", c)[1]) >= 8 && split("/", c)[0] != "0.0.0.0", false)])
    error_message = "Each admin_ssh_cidrs entry must be an IPv4 network in CIDR form, such as 198.51.100.7/32 or 198.51.100.0/24: the sources SSH is opened to must be /8 or narrower, and never 0.0.0.0, so SSH from anywhere is not offered."
  }
}

variable "enable_iap" {
  description = "Let IAP TCP forwarding reach TCP 22 of both hosts (from 35.235.240.0/20), for gcloud compute ssh --tunnel-through-iap."
  type        = bool
  default     = true
  nullable    = false

  validation {
    condition     = var.enable_iap || length(var.admin_ssh_cidrs) > 0
    error_message = "Set admin_ssh_cidrs, enable_iap = true, or both: otherwise nothing can reach either host's shell."
  }
}

variable "admin_members" {
  description = "IAM members (user:, group:, serviceAccount: or domain:) granted OS Login with sudo and, with enable_iap, the IAP tunnel on both instances, plus serviceAccountUser on the hosts' service account. gcloud compute ssh also needs compute.instances.get and compute.projects.get on the project (roles/compute.viewer has both), which is granted outside this module."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for m in var.admin_members : can(regex("^(user|group|serviceAccount|domain):[^[:space:]]+$", m))])
    error_message = "Each admin_members entry must be an IAM member such as user:ops@example.org or group:validators@example.org."
  }
}

# --- Private network ---------------------------------------------------------

variable "vpc_cidr" {
  description = "The private range the deployment owns, which holds subnet_cidr (a VPC network has no range of its own). The worker gateway's own firewall lets SSH in from it."
  type        = string
  default     = "10.42.0.0/16"
  nullable    = false

  validation {
    condition     = can(regex(local.re.private_cidr, var.vpc_cidr)) && try(cidrhost(var.vpc_cidr, 0) == split("/", var.vpc_cidr)[0], false)
    error_message = "vpc_cidr must be a network inside 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 or 100.64.0.0/10, such as 10.42.0.0/16: the worker gateway's upstream must be a private address."
  }
}

variable "subnet_cidr" {
  description = "The subnet both hosts sit in, inside vpc_cidr. The validator takes its 10th address and the worker gateway its 20th."
  type        = string
  default     = "10.42.1.0/24"
  nullable    = false

  validation {
    condition = can(regex(local.re.private_cidr, var.subnet_cidr)) && try(
      cidrhost(var.subnet_cidr, 0) == split("/", var.subnet_cidr)[0] && tonumber(split("/", var.subnet_cidr)[1]) <= 27,
    false)
    error_message = "subnet_cidr must be a network of /27 or larger inside 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 or 100.64.0.0/10, such as 10.42.1.0/24, so its 10th and 20th addresses are usable."
  }

  validation {
    condition = try(
      tonumber(split("/", var.subnet_cidr)[1]) >= tonumber(split("/", var.vpc_cidr)[1]) &&
      cidrhost("${cidrhost(var.subnet_cidr, 0)}/${split("/", var.vpc_cidr)[1]}", 0) == cidrhost(var.vpc_cidr, 0),
    false)
    error_message = "subnet_cidr must lie inside vpc_cidr."
  }
}

variable "p2p_forwarding" {
  description = "For a project whose organization policy denies external IPs on VMs (constraints/compute.vmExternalIpAccess). True gives the validator VM no external IP: the static P2P address then belongs to protocol-forwarding rules for UDP 49590 and 49594 that deliver to the validator without address translation, and a Cloud Router with Cloud NAT carries its outbound traffic. Outbound P2P then leaves from the NAT address, not from the static one, and the node must accept packets addressed to the forwarded IP (validator_public_ip), which is not an address of its network interface, so next_steps prints both P2P listeners as 0.0.0.0. The worker gateway gets no external IP either: its static address belongs to forwarding rules for TCP 80 and 443 that deliver to it the same way, and it accepts packets addressed to gateway_public_ip. Changing this after the first apply edits the validator's network interface in place."
  type        = bool
  default     = false
  nullable    = false
}

# --- Machines and disks ------------------------------------------------------

variable "validator_instance_type" {
  description = "The validator's machine type. Its boot disk and its data disk are Hyperdisk Balanced, so the type must be of a series that takes it, such as C3, C3D, C4 or N4 (N2 and E2 do not). Null means c3-standard-8 on testnet (4 cores, 32 GiB) and c3d-standard-16 on mainnet (8 cores, 64 GiB). Mainnet refuses a type with fewer than 8 physical cores or less than 32 GiB nominal, the node scripts' validator floor. The default keeps the floor's 8 cores and has 64 GiB, the memory of the scripts' recommended tier for a mainnet validator (16 cores, 64 GB, 4000 GB of disk)."
  type        = string
  default     = null

  validation {
    condition     = var.validator_instance_type == null || can(regex("^[a-z][a-z0-9]*-[a-z0-9-]+$", var.validator_instance_type))
    error_message = "validator_instance_type must be null or a machine type such as c3d-standard-16."
  }
}

variable "gateway_instance_type" {
  description = "The worker gateway's machine type. Its boot disk is pd-balanced, a Persistent Disk, so the type must be of a series that takes it, such as E2, N2 or C3 (C4 and N4 do not). Null means e2-standard-2."
  type        = string
  default     = null

  validation {
    condition     = var.gateway_instance_type == null || can(regex("^[a-z][a-z0-9]*-[a-z0-9-]+$", var.gateway_instance_type))
    error_message = "gateway_instance_type must be null or a machine type such as e2-standard-2."
  }
}

variable "data_disk_size_gb" {
  description = "The validator's Hyperdisk Balanced data disk in GiB. Null means 500 on testnet and 2000 on mainnet; the floor is 350 and 2000. A disk can grow later but never shrink."
  type        = number
  default     = null

  validation {
    condition     = var.data_disk_size_gb == null || try(var.data_disk_size_gb >= local.disk_floor[var.network].size && var.data_disk_size_gb <= 65536 && floor(var.data_disk_size_gb) == var.data_disk_size_gb, false)
    error_message = "data_disk_size_gb must be a whole number of GiB from the network's floor (testnet 350, mainnet 2000) to 65536, Hyperdisk Balanced's largest disk."
  }
}

variable "data_disk_iops" {
  description = "The data disk's provisioned IOPS. Null means 15000 on testnet and 20000 on mainnet, which are also the floors."
  type        = number
  default     = null

  # Hyperdisk Balanced provisions at most 160000 IOPS, and 500 per GiB, which
  # the size floor already allows.
  validation {
    condition     = var.data_disk_iops == null || try(var.data_disk_iops >= local.disk_floor[var.network].iops && var.data_disk_iops <= 160000 && floor(var.data_disk_iops) == var.data_disk_iops, false)
    error_message = "data_disk_iops must be a whole number from the network's floor (testnet 15000, mainnet 20000) to 160000, Hyperdisk Balanced's most."
  }
}

variable "data_disk_throughput" {
  description = "The data disk's provisioned throughput in MiB/s. Null means 300; the floor is 240 on testnet and 300 on mainnet."
  type        = number
  default     = null

  # Hyperdisk Balanced provisions at most 2400 MiB/s, and IOPS/4, which the
  # IOPS floor already allows.
  validation {
    condition     = var.data_disk_throughput == null || try(var.data_disk_throughput >= local.disk_floor[var.network].throughput && var.data_disk_throughput <= 2400 && floor(var.data_disk_throughput) == var.data_disk_throughput, false)
    error_message = "data_disk_throughput must be a whole number of MiB/s from the network's floor (testnet 240, mainnet 300) to 2400, Hyperdisk Balanced's most."
  }

  # It also needs at least IOPS/256, which a large data_disk_iops can pass.
  validation {
    condition     = var.data_disk_throughput == null || try(var.data_disk_throughput >= coalesce(var.data_disk_iops, local.disk_default[var.network].iops) / 256, false)
    error_message = "data_disk_throughput must be at least data_disk_iops/256 MiB/s, the least Hyperdisk Balanced allows at that IOPS."
  }
}

variable "disk_kms_key" {
  description = "A Cloud KMS key of your own for every disk: both boot disks and the data disk, as projects/P/locations/L/keyRings/R/cryptoKeys/K. Empty encrypts them with Google's own key. The project's Compute Engine service agent needs roles/cloudkms.cryptoKeyEncrypterDecrypter on it. Honoured at the first apply only: a later change would replace the data disk and the validator, whose boot disk holds the stored passphrase credential, so the plan stops on their prevent_destroy."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.disk_kms_key == "" || can(regex("^projects/[a-z0-9-]+/locations/[a-z0-9-]+/keyRings/[A-Za-z0-9_-]+/cryptoKeys/[A-Za-z0-9_-]+$", var.disk_kms_key))
    error_message = "disk_kms_key must be empty or a Cloud KMS key name, such as projects/my-project/locations/us-central1/keyRings/tn/cryptoKeys/data."
  }
}

# --- Image -------------------------------------------------------------------

variable "ubuntu_version" {
  description = "The Ubuntu Server LTS release both hosts boot: 26.04 (recommended) or 24.04, the mainnet floor."
  type        = string
  default     = "26.04"
  nullable    = false

  validation {
    condition     = contains(["24.04", "26.04"], var.ubuntu_version)
    error_message = "ubuntu_version must be 24.04 or 26.04."
  }
}

# --- Opt-in backups ----------------------------------------------------------

variable "node_keys_backup" {
  description = "Opt-in: a bucket in your own project for node-keys/ archives you upload from a workstation (writers can only add objects, readers can read; versioned, encrypted, retention-protected)."
  type = object({
    enabled        = bool
    writers        = list(string) # IAM members, e.g. "user:..." or "group:..."
    readers        = list(string) # IAM members
    retention_days = number
  })
  default = { enabled = false, writers = [], readers = [], retention_days = 365 }

  validation {
    condition     = !var.node_keys_backup.enabled || (length(var.node_keys_backup.writers) > 0 && length(var.node_keys_backup.readers) > 0)
    error_message = "node_keys_backup needs at least one writer and one reader when enabled."
  }

  validation {
    condition     = !var.node_keys_backup.enabled || length(setintersection(toset(var.node_keys_backup.writers), toset(var.node_keys_backup.readers))) == 0
    error_message = "A member may not be both a writer and a reader of node_keys_backup: keep the people who can add archives apart from those who can read them."
  }

  validation {
    condition     = !var.node_keys_backup.enabled || alltrue([for m in concat(var.node_keys_backup.writers, var.node_keys_backup.readers) : can(regex("^(user|group|serviceAccount|domain):[^[:space:]]+$", m))])
    error_message = "Each node_keys_backup writer and reader must be an IAM member such as user:ops@example.org or group:validators@example.org."
  }

  validation {
    condition     = !var.node_keys_backup.enabled || (var.node_keys_backup.retention_days >= 1 && floor(var.node_keys_backup.retention_days) == var.node_keys_backup.retention_days)
    error_message = "node_keys_backup.retention_days must be a whole number of days, at least 1."
  }
}

variable "data_disk_snapshots" {
  description = "Opt-in: scheduled incremental snapshots of the validator data disk."
  type = object({
    enabled           = bool
    daily_retention   = number # days
    monthly_retention = number # months; 0 for none
  })
  default = { enabled = false, daily_retention = 14, monthly_retention = 12 }

  validation {
    condition     = !var.data_disk_snapshots.enabled || (var.data_disk_snapshots.daily_retention >= 1 && floor(var.data_disk_snapshots.daily_retention) == var.data_disk_snapshots.daily_retention)
    error_message = "data_disk_snapshots.daily_retention must be a whole number of days, at least 1."
  }

  # A Compute Engine snapshot schedule runs hourly, daily or weekly, so there
  # is no monthly tier to build here.
  validation {
    condition     = !var.data_disk_snapshots.enabled || var.data_disk_snapshots.monthly_retention == 0
    error_message = "Google Cloud keeps no monthly snapshots in this root: set data_disk_snapshots.monthly_retention to 0 (daily_retention alone sets how long snapshots are kept)."
  }
}

# --- Key generation ----------------------------------------------------------

variable "validator_address" {
  description = "The validator's execution address (on mainnet its Safe), filled into the printed key generation command. Empty prints a placeholder."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.validator_address == "" || (can(regex("^0[xX][0-9a-fA-F]{40}$", var.validator_address)) && !can(regex("^0[xX]0{40}$", var.validator_address)))
    error_message = "validator_address must be empty or 0x followed by 40 hex digits, and not the zero address."
  }
}

variable "node_release_tag" {
  description = "The node release the printed key generation installs (--release-tag): on testnet vX.Y.Z-adiri, such as v0.18.0-adiri; on mainnet vX.Y.Z, such as v1.0.0. Empty prints a placeholder."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.node_release_tag == "" || can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+(-adiri)?(-rc[0-9]+)?$", var.node_release_tag))
    error_message = "node_release_tag must be empty or a release tag such as v0.18.0-adiri."
  }

  validation {
    condition     = var.node_release_tag == "" || var.network != "testnet" || can(regex("-adiri(-rc[0-9]+)?$", var.node_release_tag))
    error_message = "On testnet node_release_tag must be a testnet release, vX.Y.Z-adiri (or a release candidate, vX.Y.Z-adiri-rcN)."
  }

  validation {
    condition     = var.node_release_tag == "" || var.network != "mainnet" || can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.node_release_tag))
    error_message = "On mainnet node_release_tag must be a mainnet release, vX.Y.Z (release candidates are testnet only)."
  }
}

variable "min_scripts_release" {
  description = "The oldest node-scripts release whose setup-gateway.sh, key generation and checks this deployment relies on, such as scripts-v2.3.0. First boot refuses a host whose installed scripts are older."
  type        = string
  default     = "scripts-v2.3.0"
  nullable    = false

  validation {
    condition     = can(regex(local.re.release, var.min_scripts_release))
    error_message = "min_scripts_release must be a node-scripts release tag, such as scripts-v2.3.0: each part 0 or a number of up to four digits with no leading zero."
  }
}

variable "trusted_nodes_file" {
  description = "A local path to the trusted hubs map (public data), written to the validator at first boot as /etc/telcoin-first-boot/trusted-nodes.yaml; it travels in the instance metadata. Empty means you copy it to the host yourself; next_steps names the path."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.trusted_nodes_file == "" || try(length(file(var.trusted_nodes_file)) <= 65536, false)
    error_message = "trusted_nodes_file must be empty or a readable text file of at most 64 KiB, the limit setup-node.sh applies to --trusted-nodes."
  }
}

# --- Worker gateway ----------------------------------------------------------

variable "redirect_queries_url" {
  description = "The public RPC the worker gateway sends queries to. Empty means the network's own."
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = var.redirect_queries_url == "" || (can(regex(local.re.url, var.redirect_queries_url)) && alltrue([for p in regexall(local.re.url_port, var.redirect_queries_url) : tonumber(p[0]) <= 65535]))
    error_message = "redirect_queries_url must be empty or an http(s):// URL whose host is labels of letters, digits and inner dashes joined by single dots, with a port from 1 to 65535 and no leading zero, and a path of letters, digits and . _ / - only."
  }
}

variable "gateway_rate_limit_submissions" {
  description = "Submissions a second the worker gateway keeps for eth_sendRawTransaction; 0 turns the reservation off."
  type        = number
  default     = 300
  nullable    = false

  validation {
    condition     = var.gateway_rate_limit_submissions >= 0 && var.gateway_rate_limit_submissions <= 999999 && floor(var.gateway_rate_limit_submissions) == var.gateway_rate_limit_submissions
    error_message = "gateway_rate_limit_submissions must be a whole number from 0 to 999999."
  }
}

locals {
  zone       = coalesce(var.zone, "${var.region}-a")
  gateway_vm = var.gateway_enabled && var.rpc_domain != ""

  # Physical cores count (a vCPU is a hyperthread); the mainnet type has twice
  # the memory floor, for the reason validator_instance_type gives.
  validator_type = coalesce(var.validator_instance_type, var.network == "mainnet" ? "c3d-standard-16" : "c3-standard-8")
  gateway_type   = coalesce(var.gateway_instance_type, "e2-standard-2")
  data_disk = {
    size       = coalesce(var.data_disk_size_gb, local.disk_default[var.network].size)
    iops       = coalesce(var.data_disk_iops, local.disk_default[var.network].iops)
    throughput = coalesce(var.data_disk_throughput, local.disk_default[var.network].throughput)
  }
  # Null lets Compute Engine use Google's own key.
  kms_key = var.disk_kms_key != "" ? var.disk_kms_key : null

  boot_disk_gb     = 50
  data_device_name = "tn-data"
  data_device      = "/dev/disk/by-id/google-${local.data_device_name}"
  image_family     = { "24.04" = "ubuntu-2404-lts-amd64", "26.04" = "ubuntu-2604-lts-amd64" }[var.ubuntu_version]
  # cloud-init on Ubuntu's images creates this user before it runs user data.
  login_user = "ubuntu"

  validator_private_ip = cidrhost(var.subnet_cidr, 10)
  gateway_private_ip   = cidrhost(var.subnet_cidr, 20)

  name = {
    validator = "${var.name_prefix}-validator"
    gateway   = "${var.name_prefix}-gateway"
  }
  tag       = local.name
  host_tags = var.gateway_enabled ? [local.tag.validator, local.tag.gateway] : [local.tag.validator]
  iap_range = "35.235.240.0/20"

  # Compute Engine's limit for one metadata value (256 KB).
  metadata_value_limit = 262144

  trusted_nodes_content = var.trusted_nodes_file != "" ? file(var.trusted_nodes_file) : ""

  session_flags = "--project ${var.project} --zone ${local.zone}${var.enable_iap ? " --tunnel-through-iap" : ""}"
  session_commands = {
    validator = "gcloud compute ssh ${local.name.validator} ${local.session_flags}"
    gateway   = local.gateway_vm ? "gcloud compute ssh ${local.name.gateway} ${local.session_flags}" : ""
  }
}
