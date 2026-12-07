# p2p_forwarding: off by default, and on for a project that denies external
# IPs on VMs.

mock_provider "google" {

  override_data {
    target = data.google_compute_image.ubuntu
    values = { self_link = "https://www.googleapis.com/compute/v1/projects/ubuntu-os-cloud/global/images/ubuntu-2604-lts-amd64-v20261101" }
  }

  # An override gives each machine type every attribute; the root reads only
  # name, guest_cpus and memory_mb.
  override_data {
    target = data.google_compute_machine_types.validator
    values = { machine_types = [{ name = "c3-standard-8", guest_cpus = 8, memory_mb = 32768, accelerators = [], architecture = "", deprecated = [], description = "", is_shared_cpus = false, maximum_persistent_disks = 0, maximum_persistent_disks_size_gb = 0, self_link = "" }] }
  }

  override_resource {
    target = google_compute_address.validator_public
    values = { address = "203.0.113.10" }
  }

  override_resource {
    target = google_compute_address.gateway_public
    values = { address = "203.0.113.20" }
  }
}

variables {
  project = "tn-test-project"
}

run "off_by_default" {
  command = plan

  assert {
    condition = (
      length(google_compute_forwarding_rule.p2p) == 0 && length(google_compute_target_instance.validator) == 0 &&
      length(google_compute_router.main) == 0 && length(google_compute_router_nat.main) == 0
    )
    error_message = "Without p2p_forwarding there are no forwarding rules, target instance, router or NAT."
  }

  assert {
    condition     = length(google_compute_instance.validator.network_interface[0].access_config) == 1 && google_compute_instance.validator.network_interface[0].access_config[0].nat_ip == "203.0.113.10"
    error_message = "Without p2p_forwarding the validator's external IP is the static address."
  }

  assert {
    condition     = strcontains(output.next_steps, "  --listener-primary /ip4/10.42.1.10/udp/49590/quic-v1\n  --listener-worker  /ip4/10.42.1.10/udp/49594/quic-v1\n") && !strcontains(output.next_steps, "/ip4/0.0.0.0/")
    error_message = "Without p2p_forwarding the printed listeners are the validator's private address, which takes the static IP's traffic after 1:1 NAT."
  }
}

run "forwarding_on" {
  command = plan

  variables {
    p2p_forwarding = true
  }

  assert {
    condition     = length(google_compute_instance.validator.network_interface[0].access_config) == 0
    error_message = "With p2p_forwarding the validator has no external IP."
  }

  assert {
    condition = (
      toset(keys(google_compute_forwarding_rule.p2p)) == toset(["49590", "49594"]) &&
      alltrue([
        for port, r in google_compute_forwarding_rule.p2p :
        r.ip_address == "203.0.113.10" && r.ip_protocol == "UDP" && r.port_range == port &&
        r.load_balancing_scheme == "EXTERNAL" && r.network_tier == "PREMIUM" && r.region == "us-central1"
      ])
    )
    error_message = "One EXTERNAL UDP forwarding rule per P2P port, on the static address."
  }

  assert {
    condition = (
      length(google_compute_target_instance.validator) == 1 &&
      google_compute_target_instance.validator[0].nat_policy == "NO_NAT" &&
      google_compute_target_instance.validator[0].zone == "us-central1-a" &&
      alltrue([for r in google_compute_forwarding_rule.p2p : r.target == google_compute_target_instance.validator[0].self_link])
    )
    error_message = "The rules target one target instance of the validator, with no address translation."
  }

  assert {
    condition = (
      length(google_compute_router.main) == 1 && length(google_compute_router_nat.main) == 1 &&
      google_compute_router_nat.main[0].nat_ip_allocate_option == "AUTO_ONLY" &&
      google_compute_router_nat.main[0].region == "us-central1"
    )
    error_message = "Outbound traffic needs one Cloud Router with Cloud NAT."
  }

  # Its first-boot input does not change either: host-plan takes the mode
  # only for the listeners of next_steps, and its tests show the validator's
  # user data the same either way. OpenTofu cannot compare this run with
  # off_by_default without applying the root.
  assert {
    condition     = output.validator_public_ip == "203.0.113.10"
    error_message = "The static address stays the validator's public IP."
  }

  # Packets reach the VM addressed to the static IP, so the node listens on
  # every address; it still advertises the static IP.
  assert {
    condition     = strcontains(output.next_steps, "  --external-primary /ip4/203.0.113.10/udp/49590/quic-v1\n  --external-worker  /ip4/203.0.113.10/udp/49594/quic-v1\n  --listener-primary /ip4/0.0.0.0/udp/49590/quic-v1\n  --listener-worker  /ip4/0.0.0.0/udp/49594/quic-v1\n") && !strcontains(output.next_steps, "/ip4/10.42.1.10/")
    error_message = "With p2p_forwarding the printed listeners are 0.0.0.0, and the externals the static IP."
  }
}

run "forwarding_on_with_gateway" {
  command = plan

  variables {
    p2p_forwarding = true
    rpc_domain     = "rpc.example.org"
  }

  assert {
    condition     = length(google_compute_instance.gateway[0].network_interface[0].access_config) == 0
    error_message = "With p2p_forwarding the gateway has no external IP either."
  }

  assert {
    condition = (
      toset(keys(google_compute_forwarding_rule.gateway)) == toset(["80", "443"]) &&
      alltrue([
        for port, r in google_compute_forwarding_rule.gateway :
        r.ip_address == "203.0.113.20" && r.ip_protocol == "TCP" && r.port_range == port &&
        r.load_balancing_scheme == "EXTERNAL" && r.target == google_compute_target_instance.gateway[0].self_link
      ]) &&
      google_compute_target_instance.gateway[0].nat_policy == "NO_NAT"
    )
    error_message = "One EXTERNAL TCP forwarding rule each for 80 and 443 on the gateway's static address, to its target instance without translation."
  }
}

run "no_gateway_forwarding_without_the_vm" {
  command = plan

  variables {
    p2p_forwarding = true
  }

  assert {
    condition     = length(google_compute_forwarding_rule.gateway) == 0 && length(google_compute_target_instance.gateway) == 0
    error_message = "Before rpc_domain is set there is no gateway VM, so no gateway forwarding."
  }
}
