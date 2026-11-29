# =============================================================================
# Public map shapes — edge cache and request guard (opuspopuli#1498)
# =============================================================================
#
# The region worker publishes each build of the map shapes to the node's
# Supabase Storage as content-addressed JSON:
#
#   shapes/<version>/region-<TYPE>.json, county-<fips>.json   max-age 1 year
#   shapes/manifest.json  (names the current version)          max-age 60s
#
# A versioned file never changes, so the edge may keep it for as long as the
# origin says; only the manifest comes back to the Studio, about once a
# minute per data centre. Cloudflare doesn't cache .json by default, hence
# the cache rule. While the Studio is unreachable the manifest can't be
# revalidated, so the map is missing until it returns; the pages still load.
#
# ONE ruleset per phase per ZONE: these are zone-wide, so they're created only
# where manage_zone_rulesets is set — one workspace per zone. That workspace
# guards every region's assets host on the zone: list the others in
# additional_assets_hostnames, and set assets_guarded_elsewhere in theirs.
# An existing dashboard-made ruleset is adopted through import_rulesets
# (import.tf) under its existing name (a different name replaces it, which
# drops every rule in it for a moment); its rules are replaced by these.
#
# The API token needs Zone > Cache Rules: Edit and Zone > Zone WAF: Edit for
# these, beyond the README's base scopes.
# -----------------------------------------------------------------------------

resource "cloudflare_ruleset" "shapes_cache" {
  count       = local.shapes_rulesets ? 1 : 0
  zone_id     = var.cloudflare_zone_id
  name        = coalesce(var.cache_ruleset_name, "${local.name_prefix} cache")
  description = "Edge cache for the published map shapes"
  kind        = "zone"
  phase       = "http_request_cache_settings"

  rules {
    description = "Cache published shapes as long as the origin allows"
    expression  = "(http.host in {${local.assets_hosts_expr}} and starts_with(http.request.uri.path, \"${local.shapes_path}\"))"
    action      = "set_cache_settings"
    enabled     = true

    action_parameters {
      cache = true

      # A year for a versioned file, a minute for the manifest: whatever the
      # file declares.
      edge_ttl {
        mode = "respect_origin"
      }

      # The files are named by their content and take no query string, so
      # one is never part of the key: `?r=<random>` would otherwise miss the
      # cache on every request and send each one to the Studio.
      cache_key {
        custom_key {
          query_string {
            exclude = ["*"]
          }
        }
      }
    }
  }
}

resource "cloudflare_ruleset" "assets_guard" {
  count       = local.shapes_rulesets ? 1 : 0
  zone_id     = var.cloudflare_zone_id
  name        = coalesce(var.firewall_ruleset_name, "${local.name_prefix} firewall")
  description = "The assets host serves reads of the shapes bucket and nothing else"
  kind        = "zone"
  phase       = "http_request_firewall_custom"

  # cloudflared appears to match its ingress path as sent, and Kong resolves
  # `..` and percent-encoded dots before routing, so `/storage/v1/object/
  # public/shapes/../../../auth/v1/…` could pass the tunnel and reach another
  # Kong route. Refused here: any path outside the shapes prefix once
  # Cloudflare normalises it, any raw path that normalising changes, and —
  # so this holds even if the zone's URL normalisation is ever turned off —
  # any raw path with `..`, `%`, `//` or a backslash. Published keys are
  # `<hex>/<name>.json` and never need one.
  rules {
    description = "Only plain paths under the shapes bucket"
    expression  = "(http.host in {${local.assets_hosts_expr}} and (not starts_with(http.request.uri.path, \"${local.shapes_path}\") or raw.http.request.uri.path ne http.request.uri.path or raw.http.request.uri.path contains \"..\" or raw.http.request.uri.path contains \"%\" or raw.http.request.uri.path contains \"//\" or raw.http.request.uri.path contains \"\\\\\"))"
    action      = "block"
    enabled     = true
  }

  # Storage already refuses an anonymous write to the bucket; this keeps
  # anything but a read from reaching the Studio at all.
  rules {
    description = "Only reads on the assets host"
    expression  = "(http.host in {${local.assets_hosts_expr}} and not (http.request.method in {\"GET\" \"HEAD\" \"OPTIONS\"}))"
    action      = "block"
    enabled     = true
  }
}
