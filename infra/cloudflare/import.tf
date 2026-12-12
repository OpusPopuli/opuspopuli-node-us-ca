# =============================================================================
# Adopting an existing node
# =============================================================================
#
# A node bootstrapped before Terraform managed it (us-ca) already has a
# tunnel, its routes and their DNS records. Creating them again would make a
# second tunnel the Studio's cloudflared doesn't run, and leave the real one
# unmanaged; applying the config over the real one without listing all its
# routes would delete the ones left out. So the existing resources are
# imported: set the IDs scripts/cloudflare-inventory.sh prints, plan, and
# check the plan shows them imported with NO changes before anything else.
#
# Every block is empty unless its ID is set, so a new node creates as before.
# =============================================================================

import {
  for_each = var.enable_tunnel && var.import_tunnel_id != "" ? toset([var.import_tunnel_id]) : toset([])
  to       = cloudflare_zero_trust_tunnel_cloudflared.api[0]
  id       = "${var.cloudflare_account_id}/${each.value}"
}

import {
  for_each = var.enable_tunnel && var.import_tunnel_id != "" ? toset([var.import_tunnel_id]) : toset([])
  to       = cloudflare_zero_trust_tunnel_cloudflared_config.api[0]
  id       = "${var.cloudflare_account_id}/${each.value}"
}

import {
  for_each = var.enable_tunnel ? { for k, v in var.import_dns_record_ids : k => v if k == "api" } : {}
  to       = cloudflare_record.tunnel_api[0]
  id       = "${var.cloudflare_zone_id}/${each.value}"
}

import {
  for_each = var.enable_tunnel && var.enable_auth_route ? { for k, v in var.import_dns_record_ids : k => v if k == "auth" } : {}
  to       = cloudflare_record.tunnel_auth[0]
  id       = "${var.cloudflare_zone_id}/${each.value}"
}

import {
  for_each = local.shapes_assets ? { for k, v in var.import_dns_record_ids : k => v if k == "assets" } : {}
  to       = cloudflare_record.tunnel_assets[0]
  id       = "${var.cloudflare_zone_id}/${each.value}"
}

import {
  for_each = local.shapes_rulesets ? { for k, v in var.import_rulesets : k => v if k == "cache" } : {}
  to       = cloudflare_ruleset.shapes_cache[0]
  id       = "zone/${var.cloudflare_zone_id}/${each.value}"
}

import {
  for_each = local.shapes_rulesets ? { for k, v in var.import_rulesets : k => v if k == "firewall" } : {}
  to       = cloudflare_ruleset.assets_guard[0]
  id       = "zone/${var.cloudflare_zone_id}/${each.value}"
}

import {
  for_each = local.civic_record_rate_limit ? { for k, v in var.import_rulesets : k => v if k == "ratelimit" } : {}
  to       = cloudflare_ruleset.civic_record_rate_limit[0]
  id       = "zone/${var.cloudflare_zone_id}/${each.value}"
}
