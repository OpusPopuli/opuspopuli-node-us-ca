# =============================================================================
# Cloudflare Tunnel
# =============================================================================
#
# Creates an encrypted outbound-only tunnel from the Mac Studio to Cloudflare's
# edge. No inbound ports, no exposed home IP. The cloudflared daemon runs as a
# Docker container in docker-compose-prod.yml.
#
# Enabled: uat, prod (via enable_tunnel variable)
# =============================================================================

resource "random_id" "tunnel_secret" {
  count       = var.enable_tunnel ? 1 : 0
  byte_length = 32
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "api" {
  count      = var.enable_tunnel ? 1 : 0
  account_id = var.cloudflare_account_id
  # name, secret and config_src all force a NEW tunnel when they change, and
  # a new tunnel has a new token the Studio's cloudflared doesn't hold. For
  # an imported tunnel (see import.tf) each must match what exists:
  name = coalesce(var.tunnel_name, local.name_prefix)
  # Remotely managed: the ingress below is the tunnel's configuration, and a
  # connector started with a token (how bootstrap runs cloudflared) reads it.
  config_src = "cloudflare"
  secret     = random_id.tunnel_secret[0].b64_std

  lifecycle {
    # Both are only ever set at creation, and both force a NEW tunnel when
    # they "change". An imported tunnel's secret can't be read back, and the
    # provider leaves an imported tunnel's config_src null in state, so
    # without this the first plan after an import replaces the live tunnel:
    # deletes it, and the Studio's connector with it.
    ignore_changes = [secret, config_src]
  }
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "api" {
  count      = var.enable_tunnel ? 1 : 0
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.api[0].id

  # The assets route goes live only once the guard that keeps it to the
  # shapes bucket exists (assets.tf). Without this, an apply that fails on
  # the rulesets could leave the route open and unguarded.
  depends_on = [cloudflare_ruleset.assets_guard]

  config {
    # Every apply writes this, so it must say what the tunnel already does.
    warp_routing {
      enabled = var.tunnel_warp_routing
    }

    # Route API traffic to the API Gateway container over opuspopuli-network.
    # cloudflared runs as a container on the same network, so it reaches the
    # gateway by its in-network service name — not localhost, which would be
    # the cloudflared container itself.
    ingress_rule {
      hostname = local.api_hostname
      service  = "http://${var.tunnel_api_origin}:${var.tunnel_api_port}"

      origin_request {
        connect_timeout = "30s"
      }
    }

    # Supabase Auth, Storage and REST through Kong, for the browser and the
    # frontend Worker (docs/public-launch.md). Declared here because this
    # resource owns the tunnel's configuration WHOLE: a route added in the
    # dashboard and missing from this block is deleted by the next apply.
    dynamic "ingress_rule" {
      for_each = var.enable_auth_route ? [1] : []
      content {
        hostname = local.auth_hostname
        service  = "http://${var.tunnel_kong_origin}:${var.tunnel_kong_port}"

        origin_request {
          connect_timeout = "30s"
        }
      }
    }

    # Published map shapes (opuspopuli#1498): only the public `shapes`
    # bucket's read path, matched as a regex anchored at the start. Any other
    # path on this host falls through to the 404 below. cloudflared matches
    # the path as sent, before Kong resolves `..`, so assets.tf also blocks
    # any request whose path isn't already in normal form.
    dynamic "ingress_rule" {
      for_each = local.shapes_assets ? [1] : []
      content {
        hostname = local.assets_hostname
        path     = "^${local.shapes_path}"
        service  = "http://${var.tunnel_kong_origin}:${var.tunnel_kong_port}"

        origin_request {
          # Shorter than the API's: these are small static reads, and the
          # Worker reading them gives up at 1.5s anyway.
          connect_timeout = "10s"
        }
      }
    }

    # Catch-all: return 404 for unmatched hostnames
    ingress_rule {
      service = "http_status:404"
    }
  }
}