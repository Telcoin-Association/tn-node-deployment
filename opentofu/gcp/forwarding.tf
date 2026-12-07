# For a project whose organization policy denies external IPs on VMs: neither
# host has one. The gateway's static address fronts TCP 80 and 443 the same way.
# The validator has none, and its static P2P address belongs to EXTERNAL
# protocol-forwarding rules that deliver to it as it is (NO_NAT), one per P2P
# UDP port. Its outbound traffic goes through Cloud NAT. Nothing here exists
# with p2p_forwarding = false.
locals {
  p2p_ports = ["49590", "49594"]
}

resource "google_compute_target_instance" "validator" {
  count = var.p2p_forwarding ? 1 : 0

  name        = "${var.name_prefix}-validator-p2p"
  zone        = local.zone
  instance    = google_compute_instance.validator.self_link
  nat_policy  = "NO_NAT"
  description = "Delivers P2P packets addressed to the static address to the validator without address translation."
}

resource "google_compute_target_instance" "gateway" {
  count = var.p2p_forwarding && local.gateway_vm ? 1 : 0

  name        = "${var.name_prefix}-gateway-web"
  zone        = local.zone
  instance    = google_compute_instance.gateway[0].self_link
  nat_policy  = "NO_NAT"
  description = "Delivers HTTP and HTTPS packets addressed to the gateway's static address to the gateway without address translation."
}

resource "google_compute_forwarding_rule" "gateway" {
  for_each = var.p2p_forwarding && local.gateway_vm ? toset(["80", "443"]) : toset([])

  name                  = "${var.name_prefix}-gateway-tcp-${each.value}"
  region                = var.region
  ip_address            = google_compute_address.gateway_public[0].address
  ip_protocol           = "TCP"
  port_range            = each.value
  load_balancing_scheme = "EXTERNAL"
  network_tier          = "PREMIUM"
  target                = google_compute_target_instance.gateway[0].self_link
}

resource "google_compute_forwarding_rule" "p2p" {
  for_each = var.p2p_forwarding ? toset(local.p2p_ports) : toset([])

  name                  = "${var.name_prefix}-validator-p2p-${each.value}"
  region                = var.region
  ip_address            = google_compute_address.validator_public.address
  ip_protocol           = "UDP"
  port_range            = each.value
  load_balancing_scheme = "EXTERNAL"
  network_tier          = "PREMIUM"
  target                = google_compute_target_instance.validator[0].self_link
}

# Outbound only: the validator has no external IP, and apt, the installer and
# the node's own dialing need a way out. The NAT address is chosen by Google,
# so outbound P2P does not come from the static address.
resource "google_compute_router" "main" {
  count = var.p2p_forwarding ? 1 : 0

  name    = "${var.name_prefix}-router"
  region  = var.region
  network = google_compute_network.main.id
}

resource "google_compute_router_nat" "main" {
  count = var.p2p_forwarding ? 1 : 0

  name                               = "${var.name_prefix}-nat"
  region                             = var.region
  router                             = google_compute_router.main[0].name
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}
