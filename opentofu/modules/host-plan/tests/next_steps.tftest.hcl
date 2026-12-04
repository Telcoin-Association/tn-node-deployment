# The operator's command list. The order checks compare how much text comes
# before each command, or list each numbered step's number and first word.

variables {
  role_set              = { validator = true, gateway = true }
  network               = "testnet"
  cloud                 = "gcp"
  login_user            = "ubuntu"
  validator_public_ip   = "203.0.113.10"
  validator_private_ip  = "10.42.1.10"
  gateway_public_ip     = "203.0.113.20"
  gateway_private_ip    = "10.42.1.20"
  vpc_cidr              = "10.42.0.0/16"
  admin_ssh_cidrs       = []
  rpc_domain            = ""
  data_device           = "/dev/disk/by-id/google-tn-data"
  trusted_nodes_content = "hub-key: {}\n"
  validator_address     = "0x1111111111111111111111111111111111111111"
  session_commands = {
    validator = "gcloud compute ssh tn-validator --tunnel-through-iap"
    gateway   = "gcloud compute ssh tn-gateway --tunnel-through-iap"
  }
}

run "testnet" {
  command = plan

  variables {
    rpc_domain = "rpc.example.org"
  }

  assert {
    condition = alltrue([for want in [
      "ARGS=(--network testnet --install-method release --release-tag vX.Y.Z-adiri\n",
      "# Each host needs node scripts scripts-v2.3.0 or newer: first boot\n",
      "Replace vX.Y.Z-adiri with the current testnet release\n#    from the telcoin-network releases page",
      "--address 0x1111111111111111111111111111111111111111\n",
      "--external-primary /ip4/203.0.113.10/udp/49590/quic-v1\n",
      "--external-worker  /ip4/203.0.113.10/udp/49594/quic-v1\n",
      "--listener-primary /ip4/10.42.1.10/udp/49590/quic-v1\n",
      "--listener-worker  /ip4/10.42.1.10/udp/49594/quic-v1\n",
      "--admission closed --trusted-nodes /etc/telcoin-first-boot/trusted-nodes.yaml)\n",
      "printf '%s\\n' \"$PASS\" | sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh --json --phase=keygen --passphrase-stdin \"$${ARGS[@]}\" )\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/firewall-setup.sh --enable --gateway-from 10.42.1.20 --ssh-from 10.42.0.0/16\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh --json --phase=finalize \"$${ARGS[@]}\"\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/edit-config.sh --set gateway_upstream=10.42.1.20\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/install-caddy.sh --phase=rpc-advertise --rpc-domain rpc.example.org\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/check-node.sh\n",
      "gcloud compute ssh tn-validator --tunnel-through-iap",
    ] : strcontains(output.next_steps, want)])
    error_message = "The testnet steps must hold key generation, the firewall with --gateway-from 10.42.1.20, finalize, gateway_upstream=10.42.1.20 and the advertisement, with the real addresses."
  }

  assert {
    condition = (
      length(split("--phase=keygen", output.next_steps)[0]) < length(split("--phase=finalize", output.next_steps)[0]) &&
      length(split("--phase=finalize", output.next_steps)[0]) < length(split("firewall-setup.sh --enable", output.next_steps)[0]) &&
      length(split("firewall-setup.sh --enable", output.next_steps)[0]) < length(split("gateway_upstream=", output.next_steps)[0]) &&
      length(split("gateway_upstream=", output.next_steps)[0]) < length(split("--phase=rpc-advertise", output.next_steps)[0]) &&
      length(split("--phase=rpc-advertise", output.next_steps)[0]) < length(split("check-node.sh", output.next_steps)[0])
    )
    error_message = "The steps must run key generation, finalize, firewall, gateway_upstream, rpc-advertise and check-node in that order: firewall-setup.sh opens the P2P ports only once finalize has written the node's unit, and gateway_upstream needs the firewall's gateway rules."
  }

  assert {
    condition     = strcontains(output.next_steps, "--phase=finalize \"$${ARGS[@]}\"\n#\n# 4. Turn on the host firewall: the node's P2P ports; SSH from 10.42.0.0/16;\n#    the node's RPC and health port from the worker gateway only.\nsudo bash /home/ubuntu/telcoin-node-scripts/firewall-setup.sh --enable --gateway-from 10.42.1.20 --ssh-from 10.42.0.0/16\n#\n# 5. Let the worker gateway")
    error_message = "The firewall step comes right after finalize and right before gateway_upstream, and says that it opens the node's P2P ports."
  }

  assert {
    condition     = !strcontains(output.next_steps, "--allow-no-tpm") && !strcontains(output.next_steps, "At launch") && !strcontains(output.next_steps, "TAO")
    error_message = "Testnet has no launch block, no TAO handoff and, without allow_no_tpm, no --allow-no-tpm."
  }

  assert {
    condition     = length(split("--rpc-domain", output.next_steps)) == 2
    error_message = "Only the advertisement takes --rpc-domain: key generation on testnet must not, or it would put Caddy on the validator."
  }

  assert {
    condition     = strcontains(output.next_steps, "#\n# Paste one numbered step at a time.\n#\n# 1. Become ubuntu, the user who owns the node scripts, in a bash shell.\n#    Do this first in every new session on the host.\nsudo -iu ubuntu\n#\n# 2. Generate the keys")
    error_message = "On gcp the header ends with the paste rule, step 1 runs sudo -iu ubuntu, and key generation is step 2."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "The testnet steps are 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 gateway upstream, 6 advertise and check."
  }

  assert {
    condition     = regex("\\n# [0-9]+\\. Generate the keys[^\\n]*\\n(?:#[^\\n]*\\n)*([^\\n]*)\\n", output.next_steps)[0] == "[ -n \"$BASH_VERSION\" ] || { echo 'Not bash: type nothing more. Reconnect, run sudo -iu ubuntu, then this step.' >&2; exit 1; }"
    error_message = "The key generation step must open with the bash guard, and the guard must name the login user."
  }

  assert {
    condition     = strcontains(output.next_steps, "\n# 2. Generate the keys, then back up node-keys/ and node-info.yaml offline\n#    (OPERATOR.md 2.5). Replace vX.Y.Z-adiri with the current testnet release\n#    from the telcoin-network releases page (OPERATOR.md 7.1).\n#    Type the passphrase only at the prompts \"Key passphrase (not shown):\"\n#    and \"Key passphrase again (not shown):\".\n#    If nothing happens after you paste this step, press Enter.\n[ -n \"$BASH_VERSION\" ]") && length(split("Type the passphrase only", output.next_steps)) == 2
    error_message = "The key generation step's comments end with two lines, once: type the passphrase only at its prompt, and press Enter if a paste does nothing."
  }

  assert {
    condition     = strcontains(output.next_steps, "--trusted-nodes /etc/telcoin-first-boot/trusted-nodes.yaml)\n( trap '' TSTP; while IFS= read -rs -t 0.3 _; do :; done; IFS= read -rsp 'Key passphrase (not shown): ' PASS; echo; IFS= read -rsp 'Key passphrase again (not shown): ' PASS2; trap - TSTP; echo; [ -n \"$PASS\" ] || { echo 'The passphrase is empty: nothing ran. Paste this step again.' >&2; exit 1; }; [ \"$PASS\" = \"$PASS2\" ] || { echo 'The two passphrases differ: nothing ran. Paste this step again.' >&2; exit 1; }; printf '%s\\n' \"$PASS\" | sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh --json --phase=keygen --passphrase-stdin \"$${ARGS[@]}\" )\n#\n") && !strcontains(output.next_steps, "unset PASS") && length(split("read -rsp", output.next_steps)) == 3
    error_message = "Key generation must end with one line, a subshell. It ignores Ctrl-Z while it drops input already pending and reads the passphrase twice with IFS=, each at its own visible prompt. It then restores Ctrl-Z and prints a newline. An empty passphrase or two that differ print one line on standard error and end the subshell with status 1 before setup-node.sh runs; else it pipes the passphrase to setup-node.sh. Nothing may follow the subshell, so PASS and PASS2 never exist in the operator's shell."
  }
}

run "testnet_no_domain_yet" {
  command = plan

  assert {
    condition     = strcontains(output.next_steps, "--rpc-domain <rpc_domain>\n") && strcontains(output.next_steps, "a name of your own at the gateway's static IP,\n# 203.0.113.20.\n") && strcontains(output.next_steps, "Then set rpc_domain")
    error_message = "Before rpc_domain is set the steps say how to choose the name and apply again."
  }

  assert {
    condition     = output.tao_handoff.name == null && output.tao_handoff.record == "A" && output.tao_handoff.ipv4 == "203.0.113.20" && output.tao_handoff.note != ""
    error_message = "tao_handoff.name must stay null until rpc_domain is set."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "Before rpc_domain is set the steps keep their numbers: 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 gateway upstream, 6 advertise and check."
  }
}

run "domain_set" {
  command = plan

  variables {
    rpc_domain = "rpc.example.org"
  }

  assert {
    condition     = output.tao_handoff.name == "rpc.example.org" && output.tao_handoff.ipv4 == "203.0.113.20"
    error_message = "tao_handoff must name rpc_domain once it is set."
  }
}

run "mainnet" {
  command = plan

  variables {
    network         = "mainnet"
    admin_ssh_cidrs = ["198.51.100.7/32", "198.51.100.8/32"]
  }

  assert {
    condition = alltrue([for want in [
      "ARGS=(--network mainnet --install-method release --release-tag vX.Y.Z\n",
      "--address 0x1111111111111111111111111111111111111111\n",
      "--admission closed --trusted-nodes /etc/telcoin-first-boot/trusted-nodes.yaml)\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh --json --phase=finalize \"$${ARGS[@]}\"\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/firewall-setup.sh --enable --gateway-from 10.42.1.20 --ssh-from 198.51.100.7/32,198.51.100.8/32,10.42.0.0/16\n",
      "sudo bash /home/ubuntu/telcoin-node-scripts/edit-config.sh --set gateway_upstream=10.42.1.20\n",
    ] : strcontains(output.next_steps, want)])
    error_message = "Mainnet key generation installs the signed release, and finalize, the firewall and gateway_upstream follow with this deployment's addresses."
  }

  assert {
    condition     = !strcontains(output.next_steps, "--install-method existing") && !strcontains(output.next_steps, "--binary-path") && !strcontains(output.next_steps, "Install a telcoin-network binary") && !strcontains(output.next_steps, "At launch") && !strcontains(output.next_steps, "--genesis-dir") && !strcontains(output.next_steps, "OPERATOR.md 2.12")
    error_message = "The mainnet steps install no binary by hand and record no existing install, which update-node.sh refuses to update. They have no At launch block and no hand-off from before genesis: finalize fetches the pinned mainnet chain configs itself."
  }

  assert {
    condition = (
      length(split("--phase=keygen", output.next_steps)[0]) < length(split("--phase=finalize", output.next_steps)[0]) &&
      length(split("--phase=finalize", output.next_steps)[0]) < length(split("firewall-setup.sh --enable", output.next_steps)[0]) &&
      length(split("firewall-setup.sh --enable", output.next_steps)[0]) < length(split("gateway_upstream=", output.next_steps)[0]) &&
      length(split("gateway_upstream=", output.next_steps)[0]) < length(split("--phase=rpc-advertise", output.next_steps)[0]) &&
      length(split("--phase=rpc-advertise", output.next_steps)[0]) < length(split("check-node.sh", output.next_steps)[0]) &&
      strcontains(output.next_steps, "--phase=finalize \"$${ARGS[@]}\"\n#\n# 4. Turn on the host firewall")
    )
    error_message = "On mainnet too the steps run key generation, finalize, firewall, gateway_upstream, rpc-advertise and check-node in that order, the firewall right after finalize."
  }

  assert {
    condition     = strcontains(output.next_steps, "https://v<label>.telcoin.network/") && strcontains(output.next_steps, "Telcoin Association (TAO)") && strcontains(output.next_steps, "203.0.113.20") && strcontains(output.next_steps, "Then set rpc_domain")
    error_message = "The mainnet steps end with the default name, the TAO handoff with the gateway's static IP, and the second apply."
  }

  assert {
    condition     = !strcontains(output.next_steps, "--allow-no-tpm")
    error_message = "Mainnet key generation takes --allow-no-tpm only when asked for."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "The mainnet steps are 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 gateway upstream, 6 advertise and check."
  }

  assert {
    condition     = join("\n", regex("\\n# [0-9]+\\. Generate the keys[^\\n]*\\n(?:#[^\\n]*\\n)*([^\\n]*)\\n([^\\n]*)\\n", output.next_steps)) == "[ -n \"$BASH_VERSION\" ] || { echo 'Not bash: type nothing more. Reconnect, run sudo -iu ubuntu, then this step.' >&2; exit 1; }\nARGS=(--network mainnet --install-method release --release-tag vX.Y.Z"
    error_message = "Mainnet key generation must open with the bash guard, then define ARGS."
  }

  assert {
    condition     = strcontains(output.next_steps, "\n# 2. Generate the keys, then back up node-keys/ and node-info.yaml offline\n#    (OPERATOR.md 2.5). Replace vX.Y.Z with the current mainnet release from\n#    the telcoin-network releases page (OPERATOR.md 2.3).\n#    OPERATOR.md 6 says how the validator is approved, staked and activated.\n#    node-info.yaml is public; never send node-keys/ or the passphrase.\n#    Type the passphrase only at the prompts \"Key passphrase (not shown):\"\n#    and \"Key passphrase again (not shown):\".\n#    If nothing happens after you paste this step, press Enter.\n[ -n \"$BASH_VERSION\" ]") && length(split("Type the passphrase only", output.next_steps)) == 2
    error_message = "On mainnet the key generation step names the release placeholder and OPERATOR.md 2.3, sends the operator to OPERATOR.md 6, and its comments end with the same two lines, once."
  }

  assert {
    condition     = strcontains(output.next_steps, ")\n( trap '' TSTP; while IFS= read -rs -t 0.3 _; do :; done; IFS= read -rsp 'Key passphrase (not shown): ' PASS; echo; IFS= read -rsp 'Key passphrase again (not shown): ' PASS2; trap - TSTP; echo; [ -n \"$PASS\" ] || { echo 'The passphrase is empty: nothing ran. Paste this step again.' >&2; exit 1; }; [ \"$PASS\" = \"$PASS2\" ] || { echo 'The two passphrases differ: nothing ran. Paste this step again.' >&2; exit 1; }; printf '%s\\n' \"$PASS\" | sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh --json --phase=keygen --passphrase-stdin \"$${ARGS[@]}\" )\n#\n")
    error_message = "On mainnet key generation ends with the same one-line subshell as on testnet."
  }
}

# A session on AWS starts as ssm-user, in sh: the switch step comes first
# there too.
run "aws" {
  command = plan

  variables {
    cloud = "aws"
    session_commands = {
      validator = "aws ssm start-session --region us-east-1 --target i-0a1b2c3d4e5f60001"
      gateway   = ""
    }
  }

  assert {
    condition     = strcontains(output.next_steps, "#\n# Paste one numbered step at a time.\n#\n# 1. Become ubuntu, the user who owns the node scripts, in a bash shell.\n#    Do this first in every new session on the host.\nsudo -iu ubuntu\n#\n# 2. Generate the keys")
    error_message = "On aws step 1 runs sudo -iu ubuntu, and key generation is step 2."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "The aws testnet steps are numbered as on gcp."
  }

  assert {
    condition     = regex("\\n# [0-9]+\\. Generate the keys[^\\n]*\\n(?:#[^\\n]*\\n)*([^\\n]*)\\n", output.next_steps)[0] == "[ -n \"$BASH_VERSION\" ] || { echo 'Not bash: type nothing more. Reconnect, run sudo -iu ubuntu, then this step.' >&2; exit 1; }"
    error_message = "On aws the key generation step must open with the bash guard naming the login user."
  }

  assert {
    condition     = strcontains(output.next_steps, "#    Type the passphrase only at the prompts \"Key passphrase (not shown):\"\n#    and \"Key passphrase again (not shown):\".\n#    If nothing happens after you paste this step, press Enter.\n[ -n \"$BASH_VERSION\" ]") && length(split("Type the passphrase only", output.next_steps)) == 2
    error_message = "On aws too, the key generation step's comments end with the two lines on the prompt and on pressing Enter."
  }
}

# Mainnet with no gateway: one step fewer at the end.
run "mainnet_no_gateway" {
  command = plan

  variables {
    network            = "mainnet"
    role_set           = { validator = true, gateway = false }
    gateway_public_ip  = ""
    gateway_private_ip = ""
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Check"
    error_message = "Mainnet with no gateway: 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 check."
  }
}

run "aws_mainnet_no_gateway" {
  command = plan

  variables {
    cloud              = "aws"
    network            = "mainnet"
    role_set           = { validator = true, gateway = false }
    gateway_public_ip  = ""
    gateway_private_ip = ""
    session_commands = {
      validator = "aws ssm start-session --region us-east-1 --target i-0a1b2c3d4e5f60001"
      gateway   = ""
    }
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Check"
    error_message = "AWS mainnet with no gateway: 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 check."
  }
}

# An Azure session logs in as the login user: no switch step, and the steps
# keep their numbers.
run "azure" {
  command = plan

  variables {
    cloud = "azure"
    session_commands = {
      validator = "ssh ubuntu@203.0.113.10"
      gateway   = "ssh ubuntu@203.0.113.20"
    }
  }

  assert {
    condition     = !strcontains(output.next_steps, "sudo -iu") && !strcontains(output.next_steps, "Become")
    error_message = "On azure there is no switch step."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Generate,2 Write,3 Turn,4 Let,5 After"
    error_message = "The azure testnet steps are 1 keys, 2 finalize, 3 firewall, 4 gateway upstream, 5 advertise and check."
  }

  assert {
    condition     = regex("\\n# [0-9]+\\. Generate the keys[^\\n]*\\n(?:#[^\\n]*\\n)*([^\\n]*)\\n", output.next_steps)[0] == "[ -n \"$BASH_VERSION\" ] || { echo 'Not bash: type nothing more. Reconnect, run bash, then this step.' >&2; exit 1; }"
    error_message = "On azure the key generation step must open with the bash guard, which says to run bash."
  }

  assert {
    condition     = strcontains(output.next_steps, "#\n# Paste one numbered step at a time.\n#\n# 1. Generate the keys") && strcontains(output.next_steps, ")\n( trap '' TSTP; while IFS= read -rs -t 0.3 _; do :; done; IFS= read -rsp 'Key passphrase (not shown): ' PASS; echo; IFS= read -rsp 'Key passphrase again (not shown): ' PASS2; trap - TSTP; echo; [ -n \"$PASS\" ] || { echo 'The passphrase is empty: nothing ran. Paste this step again.' >&2; exit 1; }; [ \"$PASS\" = \"$PASS2\" ] || { echo 'The two passphrases differ: nothing ran. Paste this step again.' >&2; exit 1; }; printf '%s\\n' \"$PASS\" | sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh --json --phase=keygen --passphrase-stdin \"$${ARGS[@]}\" )\n#\n")
    error_message = "On azure the header still ends with the paste rule, and key generation ends with the same one-line subshell."
  }

  assert {
    condition     = strcontains(output.next_steps, "#    Type the passphrase only at the prompts \"Key passphrase (not shown):\"\n#    and \"Key passphrase again (not shown):\".\n#    If nothing happens after you paste this step, press Enter.\n[ -n \"$BASH_VERSION\" ]") && length(split("Type the passphrase only", output.next_steps)) == 2
    error_message = "On azure too, the key generation step's comments end with the two lines on the prompt and on pressing Enter."
  }
}

run "azure_mainnet" {
  command = plan

  variables {
    cloud   = "azure"
    network = "mainnet"
    session_commands = {
      validator = "ssh ubuntu@203.0.113.10"
      gateway   = "ssh ubuntu@203.0.113.20"
    }
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Generate,2 Write,3 Turn,4 Let,5 After"
    error_message = "The azure mainnet steps are 1 keys, 2 finalize, 3 firewall, 4 gateway upstream, 5 advertise and check."
  }

  assert {
    condition     = join("\n", regex("\\n# [0-9]+\\. Generate the keys[^\\n]*\\n(?:#[^\\n]*\\n)*([^\\n]*)\\n([^\\n]*)\\n", output.next_steps)) == "[ -n \"$BASH_VERSION\" ] || { echo 'Not bash: type nothing more. Reconnect, run bash, then this step.' >&2; exit 1; }\nARGS=(--network mainnet --install-method release --release-tag vX.Y.Z"
    error_message = "On azure mainnet key generation must open with the bash guard, then define ARGS."
  }
}

run "azure_no_gateway" {
  command = plan

  variables {
    cloud              = "azure"
    role_set           = { validator = true, gateway = false }
    gateway_public_ip  = ""
    gateway_private_ip = ""
    session_commands = {
      validator = "ssh ubuntu@203.0.113.10"
      gateway   = ""
    }
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Generate,2 Write,3 Turn,4 Check"
    error_message = "Azure testnet with no gateway: 1 keys, 2 finalize, 3 firewall, 4 check."
  }
}

run "azure_mainnet_no_gateway" {
  command = plan

  variables {
    cloud              = "azure"
    network            = "mainnet"
    role_set           = { validator = true, gateway = false }
    gateway_public_ip  = ""
    gateway_private_ip = ""
    session_commands = {
      validator = "ssh ubuntu@203.0.113.10"
      gateway   = ""
    }
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Generate,2 Write,3 Turn,4 Check"
    error_message = "Azure mainnet with no gateway: 1 keys, 2 finalize, 3 firewall, 4 check."
  }
}

run "mainnet_no_tpm_no_address" {
  command = plan

  variables {
    network           = "mainnet"
    allow_no_tpm      = true
    validator_address = ""
  }

  assert {
    condition     = strcontains(output.next_steps, "--admission closed --trusted-nodes /etc/telcoin-first-boot/trusted-nodes.yaml --allow-no-tpm)\n")
    error_message = "allow_no_tpm must add --allow-no-tpm to key generation."
  }

  assert {
    condition     = strcontains(output.next_steps, "--address 0xYOUR_VALIDATOR_SAFE\n")
    error_message = "With no validator_address the mainnet steps show the Safe placeholder."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "The mainnet steps are 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 gateway upstream, 6 advertise and check."
  }
}

run "no_gateway" {
  command = plan

  variables {
    role_set           = { validator = true, gateway = false }
    gateway_public_ip  = ""
    gateway_private_ip = ""
    rpc_domain         = "rpc.example.org"
  }

  assert {
    condition = !anytrue([for gone in [
      "--gateway-from", "gateway_upstream", "rpc-advertise", "--rpc-domain", "Worker gateway host", "TAO", "rpc_domain",
    ] : strcontains(output.next_steps, gone)])
    error_message = "With no gateway the steps must hold no gateway line."
  }

  assert {
    condition     = strcontains(output.next_steps, "firewall-setup.sh --enable --ssh-from 10.42.0.0/16\n") && strcontains(output.next_steps, "--phase=finalize") && strcontains(output.next_steps, "--admission closed --trusted-nodes")
    error_message = "With no gateway the validator steps stay, admission included."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Check"
    error_message = "With no gateway the steps are 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 check."
  }

  assert {
    condition     = strcontains(output.next_steps, "#    Type the passphrase only at the prompts \"Key passphrase (not shown):\"\n#    and \"Key passphrase again (not shown):\".\n#    If nothing happens after you paste this step, press Enter.\n[ -n \"$BASH_VERSION\" ]") && length(split("Type the passphrase only", output.next_steps)) == 2
    error_message = "With no gateway the key generation step's comments end with the same two lines, once."
  }

  assert {
    condition     = strcontains(output.next_steps, ")\n( trap '' TSTP; while IFS= read -rs -t 0.3 _; do :; done; IFS= read -rsp 'Key passphrase (not shown): ' PASS; echo; IFS= read -rsp 'Key passphrase again (not shown): ' PASS2; trap - TSTP; echo; [ -n \"$PASS\" ] || { echo 'The passphrase is empty: nothing ran. Paste this step again.' >&2; exit 1; }; [ \"$PASS\" = \"$PASS2\" ] || { echo 'The two passphrases differ: nothing ran. Paste this step again.' >&2; exit 1; }; printf '%s\\n' \"$PASS\" | sudo bash /home/ubuntu/telcoin-node-scripts/setup-node.sh --json --phase=keygen --passphrase-stdin \"$${ARGS[@]}\" )\n#\n")
    error_message = "With no gateway key generation ends with the same one-line subshell."
  }
}

run "hubs_by_hand" {
  command = plan

  variables {
    trusted_nodes_content = ""
    login_user            = "telcoin"
  }

  assert {
    condition     = strcontains(output.next_steps, "host at /etc/telcoin-first-boot/trusted-nodes.yaml") && strcontains(output.next_steps, "--trusted-nodes /etc/telcoin-first-boot/trusted-nodes.yaml)\n")
    error_message = "Without a hubs map the steps say where to put it, and key generation still names it."
  }

  assert {
    condition     = strcontains(output.next_steps, "sudo bash /home/telcoin/telcoin-node-scripts/setup-node.sh") && !strcontains(output.next_steps, "/home/ubuntu/")
    error_message = "The scripts are where the installer puts them: the login user's ~/telcoin-node-scripts."
  }

  assert {
    condition     = strcontains(output.next_steps, "# 1. Become telcoin, the user who owns the node scripts, in a bash shell.\n#    Do this first in every new session on the host.\nsudo -iu telcoin\n") && strcontains(output.next_steps, "Reconnect, run sudo -iu telcoin, then this step.") && !strcontains(output.next_steps, "ubuntu")
    error_message = "The switch step and the guard name the login user, here telcoin, never ubuntu."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "With the hubs map by hand the steps are 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 gateway upstream, 6 advertise and check."
  }
}

run "release_tag_given" {
  command = plan

  variables {
    node_release_tag = "v0.18.0-adiri"
  }

  assert {
    condition     = strcontains(output.next_steps, "ARGS=(--network testnet --install-method release --release-tag v0.18.0-adiri\n") && !strcontains(output.next_steps, "vX.Y.Z") && !strcontains(output.next_steps, "Replace")
    error_message = "A given node_release_tag is printed in place of the placeholder."
  }

  assert {
    condition     = strcontains(output.next_steps, "\n# 2. Generate the keys, then back up node-keys/ and node-info.yaml offline\n#    (OPERATOR.md 2.5).\n#    Type the passphrase only at the prompts \"Key passphrase (not shown):\"\n#    and \"Key passphrase again (not shown):\".\n#    If nothing happens after you paste this step, press Enter.\n[ -n \"$BASH_VERSION\" ]") && length(split("Type the passphrase only", output.next_steps)) == 2
    error_message = "With a release tag the key generation step's comments still end with the two lines on the prompt and on pressing Enter, once."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "With a release tag the steps are 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 gateway upstream, 6 advertise and check."
  }
}

run "release_tag_given_on_mainnet" {
  command = plan

  variables {
    network          = "mainnet"
    node_release_tag = "v1.0.0"
  }

  assert {
    condition     = strcontains(output.next_steps, "ARGS=(--network mainnet --install-method release --release-tag v1.0.0\n") && !strcontains(output.next_steps, "vX.Y.Z") && !strcontains(output.next_steps, "Replace")
    error_message = "On mainnet too a given node_release_tag is printed in place of the placeholder."
  }

  assert {
    condition     = strcontains(output.next_steps, "\n# 2. Generate the keys, then back up node-keys/ and node-info.yaml offline\n#    (OPERATOR.md 2.5).\n#    OPERATOR.md 6 says how the validator is approved, staked and activated.\n#    node-info.yaml is public; never send node-keys/ or the passphrase.\n#    Type the passphrase only at the prompts")
    error_message = "With a release tag the mainnet key generation step drops the placeholder sentence and keeps the pointer to OPERATOR.md 6."
  }

  assert {
    condition     = join(",", [for m in regexall("\\n# ([0-9]+)\\. ([A-Za-z]+)", output.next_steps) : join(" ", m)]) == "1 Become,2 Generate,3 Write,4 Turn,5 Let,6 After"
    error_message = "The mainnet steps are 1 switch user, 2 keys, 3 finalize, 4 firewall, 5 gateway upstream, 6 advertise and check."
  }
}

# Google Cloud's p2p_forwarding: P2P packets reach the validator addressed to
# its static IP, which its network interface does not carry, so a listener on
# the private address never gets them. OpenTofu cannot read run.<name> in an
# assertion, so the default rendering is passed in as test-only variables; it
# comes from an apply, since a plan run's outputs reach the next run unknown.
run "listeners_default" {
  command = apply

  variables {
    rpc_domain = "rpc.example.org"
  }

  assert {
    condition     = strcontains(output.next_steps, "  --external-primary /ip4/203.0.113.10/udp/49590/quic-v1\n  --external-worker  /ip4/203.0.113.10/udp/49594/quic-v1\n  --listener-primary /ip4/10.42.1.10/udp/49590/quic-v1\n  --listener-worker  /ip4/10.42.1.10/udp/49594/quic-v1\n") && !strcontains(output.next_steps, "0.0.0.0")
    error_message = "By default both listeners are the validator's private address."
  }
}

run "listeners_any_address" {
  command = plan

  variables {
    rpc_domain               = "rpc.example.org"
    p2p_arrives_at_public_ip = true
    default_next_steps       = run.listeners_default.next_steps
    default_user_data        = run.listeners_default.validator_user_data
    default_gateway_env      = run.listeners_default.gateway_env
  }

  assert {
    condition     = strcontains(output.next_steps, "  --external-primary /ip4/203.0.113.10/udp/49590/quic-v1\n  --external-worker  /ip4/203.0.113.10/udp/49594/quic-v1\n  --listener-primary /ip4/0.0.0.0/udp/49590/quic-v1\n  --listener-worker  /ip4/0.0.0.0/udp/49594/quic-v1\n") && !strcontains(output.next_steps, "/ip4/10.42.1.10/")
    error_message = "When P2P packets arrive addressed to the public address, both listeners are 0.0.0.0 and the externals stay the static IP."
  }

  assert {
    condition     = strcontains(output.next_steps, "(OPERATOR.md 7.1).\n#    Both listeners are 0.0.0.0: P2P packets reach this host addressed to\n#    203.0.113.10, which its network interface does not carry.\n#    Type the passphrase only at the prompts")
    error_message = "The key generation step says why the listeners are 0.0.0.0, before the lines on the passphrase prompts."
  }

  assert {
    condition     = replace(replace(output.next_steps, "ip4/0.0.0.0/udp", "ip4/10.42.1.10/udp"), "#    Both listeners are 0.0.0.0: P2P packets reach this host addressed to\n#    203.0.113.10, which its network interface does not carry.\n", "") == var.default_next_steps
    error_message = "Only the two listeners and the note on them differ from the default steps."
  }

  assert {
    condition     = output.validator_user_data == var.default_user_data && output.gateway_env == var.default_gateway_env && strcontains(output.gateway_env, "TN_FB_UPSTREAM='10.42.1.10'\n")
    error_message = "The first-boot input stays the same, and the worker gateway still reaches the node's RPC and health port at the private address."
  }
}

# Mainnet runs the testnet steps with mainnet's values: the network, the
# release placeholder and the section that explains it, the pointer to
# staking, and the note that key generation already advertises the default
# name. The testnet rendering comes from listeners_default's apply.
run "mainnet_as_testnet" {
  command = plan

  variables {
    network            = "mainnet"
    rpc_domain         = "rpc.example.org"
    default_next_steps = run.listeners_default.next_steps
  }

  assert {
    condition = replace(replace(replace(replace(output.next_steps,
      "# Telcoin Network mainnet: ", "# Telcoin Network testnet: "),
      "#    (OPERATOR.md 2.5). Replace vX.Y.Z with the current mainnet release from\n#    the telcoin-network releases page (OPERATOR.md 2.3).\n#    OPERATOR.md 6 says how the validator is approved, staked and activated.\n#    node-info.yaml is public; never send node-keys/ or the passphrase.\n",
      "#    (OPERATOR.md 2.5). Replace vX.Y.Z-adiri with the current testnet release\n#    from the telcoin-network releases page (OPERATOR.md 7.1).\n"),
      "ARGS=(--network mainnet --install-method release --release-tag vX.Y.Z\n",
      "ARGS=(--network testnet --install-method release --release-tag vX.Y.Z-adiri\n"),
    " (only for a name of\n#    your own: key generation already advertises the default one)", "") == var.default_next_steps
    error_message = "The mainnet steps differ from the testnet steps only in the network, the release placeholder and its section, the pointer to OPERATOR.md 6 and the note on the default name."
  }
}
