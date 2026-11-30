packer {
  required_version = ">= 1.14.0"

  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = "~> 1.3"
    }
  }
}

variable "region" {
  description = "Region where the image is built and where it lives. An AMI is regional: build once per Region you deploy in."
  type        = string
}

variable "source_ami_ssm_parameter" {
  description = "Public SSM parameter holding Canonical's current Ubuntu 26.04 amd64 gp3 AMI ID."
  type        = string
  default     = "/aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

variable "instance_type" {
  description = "Builder instance type (Nitro, x86_64)."
  type        = string
  default     = "c7i.large"
}

variable "root_volume_size_gib" {
  description = "Root volume size in GiB. Must equal the size of Canonical's root volume; provision.sh fails the build if it does not."
  type        = number
  default     = 8
}

variable "ami_name_prefix" {
  description = "Start of the AMI name; the build time and -nitrotpm are appended."
  type        = string
  default     = "tn-ubuntu-2604"
}

data "amazon-parameterstore" "ubuntu" {
  name   = var.source_ami_ssm_parameter
  region = var.region
}

locals {
  source_ami = data.amazon-parameterstore.ubuntu.value
  ami_name   = "${var.ami_name_prefix}-${formatdate("YYYYMMDD-hhmmss", timestamp())}-nitrotpm"
  tags = {
    Name      = local.ami_name
    SourceAMI = local.source_ami
    BaseImage = "Canonical Ubuntu 26.04 LTS amd64"
    ManagedBy = "packer"
  }
}

# The surrogate builder registers the image itself (RegisterImage), which is
# what lets tpm_support / boot_mode / imds_support be set on the AMI. The
# builder boots Canonical's AMI, provision.sh upgrades it and clones its root
# disk onto the second volume, and that volume becomes the new AMI's root.
# The AMI is private: no ami_users, ami_org_arns or ami_regions are set.
source "amazon-ebssurrogate" "ubuntu" {
  region        = var.region
  source_ami    = local.source_ami
  instance_type = var.instance_type
  ssh_username  = "ubuntu"

  ami_name        = local.ami_name
  ami_description = "Ubuntu 26.04 LTS with NitroTPM 2.0 for Telcoin Network validators (source ${local.source_ami})"

  tpm_support             = "v2.0"
  boot_mode               = "uefi"
  imds_support            = "v2.0"
  ena_support             = true
  ami_virtualization_type = "hvm"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  launch_block_device_mappings {
    device_name           = "/dev/xvdf"
    volume_size           = var.root_volume_size_gib
    volume_type           = "gp3"
    delete_on_termination = true
  }

  ami_root_device {
    source_device_name    = "/dev/xvdf"
    device_name           = "/dev/sda1"
    volume_size           = var.root_volume_size_gib
    volume_type           = "gp3"
    delete_on_termination = true
  }

  run_tags      = { Purpose = "tn-ami-build" }
  tags          = local.tags
  snapshot_tags = local.tags
}

build {
  sources = ["source.amazon-ebssurrogate.ubuntu"]

  provisioner "shell" {
    script          = "${path.root}/provision.sh"
    execute_command = "sudo -E bash '{{ .Path }}'"
  }
}
