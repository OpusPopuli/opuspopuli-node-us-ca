# =============================================================================
# Cloudflare DNS Records
# =============================================================================

# -----------------------------------------------------------------------------
# Tunnel CNAME — routes api.* to the tunnel
# -----------------------------------------------------------------------------

resource "cloudflare_record" "tunnel_api" {
  count   = var.enable_tunnel ? 1 : 0
  zone_id = var.cloudflare_zone_id
  name    = local.api_subdomain
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api[0].id}.cfargotunnel.com"
  type    = "CNAME"
  proxied = true
  comment = "Cloudflare Tunnel for ${local.name_prefix} API"
}

# -----------------------------------------------------------------------------
# Auth CNAME — routes auth-<region> to the same tunnel (docs/public-launch.md)
# -----------------------------------------------------------------------------

resource "cloudflare_record" "tunnel_auth" {
  count   = var.enable_tunnel && var.enable_auth_route ? 1 : 0
  zone_id = var.cloudflare_zone_id
  name    = local.auth_subdomain
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api[0].id}.cfargotunnel.com"
  type    = "CNAME"
  proxied = true
  comment = "Supabase through Kong for ${local.name_prefix}"
}

# -----------------------------------------------------------------------------
# Frontend CNAME — routes app.* to the Workers-deployed frontend
# -----------------------------------------------------------------------------
# The custom domain is configured via wrangler.toml or Cloudflare dashboard
# when running `pnpm cf:deploy`. This DNS record is created here for
# environments where Terraform manages DNS.

resource "cloudflare_record" "frontend_app" {
  count   = var.enable_frontend && var.frontend_worker_subdomain != "" ? 1 : 0
  zone_id = var.cloudflare_zone_id
  name    = local.app_subdomain
  content = var.frontend_worker_subdomain
  type    = "CNAME"
  proxied = true
  comment = "Cloudflare Workers frontend for ${local.name_prefix}"
}

# -----------------------------------------------------------------------------
# Assets CNAME — routes assets.* to the same tunnel (opuspopuli#1498)
# -----------------------------------------------------------------------------

resource "cloudflare_record" "tunnel_assets" {
  count   = local.shapes_assets ? 1 : 0
  zone_id = var.cloudflare_zone_id
  name    = local.assets_subdomain
  content = "${cloudflare_zero_trust_tunnel_cloudflared.api[0].id}.cfargotunnel.com"
  type    = "CNAME"
  proxied = true
  comment = "Public map shapes for ${local.name_prefix}, served from the node's storage"

  # Not resolvable until its guard exists (assets.tf).
  depends_on = [cloudflare_ruleset.assets_guard]

  lifecycle {
    precondition {
      condition     = var.manage_zone_rulesets || var.assets_guarded_elsewhere
      error_message = "The assets host needs the zone's firewall guard: set manage_zone_rulesets here, or, if another workspace owns this zone's rulesets and lists this host in its additional_assets_hostnames, set assets_guarded_elsewhere."
    }
  }
}
