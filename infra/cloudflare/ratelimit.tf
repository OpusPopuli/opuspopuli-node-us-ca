# =============================================================================
# Civic-record detail pages — a per-client rate limit (opuspopuli#1456, #73)
# =============================================================================
#
# Each civic-record detail page (/region/{propositions,bills,representatives,
# legislative-committees}/<id>) renders its metadata on the frontend Worker
# with one read of the gateway. A well-formed but random id misses the edge
# cache every time, so one client requesting /region/bills/<random-uuid> in a
# loop makes the Worker spend a gateway read per request. Those reads come out
# of the Worker's budget, not the client's, so one client could use up what
# crawlers' metadata reads depend on, and pages would fall back to generic
# titles. Malformed ids already cost no read (opuspopuli#1463).
#
# This blocks, for ten seconds, one address that asks for more than
# `civic_record_rate_limit` detail pages in ten seconds, counted per data
# centre. A reader opening pages by hand stays far below it. Verified crawlers
# are exempt: their metadata reads are what the limit protects.
#
# Within Cloudflare's free plan: one rate limiting rule per zone, counted by
# IP, a ten-second period and a ten-second block, and an expression that may
# use only the path and the verified-bot field. So the rule cannot name the
# app host; it applies to /region/<kind>/<id> on every host of the zone,
# which only the frontend serves.
#
# ONE ruleset per phase per ZONE, like assets.tf: created only where
# manage_zone_rulesets is set. An existing dashboard-made rate limiting
# ruleset is adopted through import_rulesets["ratelimit"] under its existing
# name (ratelimit_ruleset_name); its rule is replaced by this one.
#
# The API token's Zone WAF: Edit scope (already needed by assets.tf) covers it.
# -----------------------------------------------------------------------------

resource "cloudflare_ruleset" "civic_record_rate_limit" {
  count       = local.civic_record_rate_limit ? 1 : 0
  zone_id     = var.cloudflare_zone_id
  name        = coalesce(var.ratelimit_ruleset_name, "${local.name_prefix} rate limit")
  description = "One client can't spend the frontend's gateway reads on civic-record pages"
  kind        = "zone"
  phase       = "http_ratelimit"

  rules {
    description = "Civic-record detail pages, per client"
    expression  = "(http.request.uri.path wildcard r\"/region/*/*\" and not cf.client.bot)"
    action      = "block"
    enabled     = true

    ratelimit {
      characteristics     = ["cf.colo.id", "ip.src"]
      period              = 10
      requests_per_period = var.civic_record_rate_limit
      mitigation_timeout  = 10
    }
  }
}
