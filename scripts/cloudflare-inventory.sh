#!/usr/bin/env bash
# =============================================================================
# Cloudflare inventory — READ-ONLY. What an existing node already has, so
# Terraform can adopt it (infra/cloudflare/import.tf) instead of recreating it.
#
# Prints, for the account and zone you point it at:
#   - each tunnel: id, name, status
#   - the chosen tunnel's routes (ingress): hostname, path, service
#   - the DNS records pointing at that tunnel: id, name, proxied
#   - the zone's cache and custom-firewall rulesets, if any: id, rule names
# and ends with the prod.tfvars lines to paste.
#
# Only GET requests. The token is read from the environment and never
# printed. Nothing here is secret: tunnel and record IDs are visible in
# public DNS (<tunnel id>.cfargotunnel.com).
#
# Usage:
#   CLOUDFLARE_API_TOKEN=... CLOUDFLARE_ACCOUNT_ID=... CLOUDFLARE_ZONE_ID=... \
#     scripts/cloudflare-inventory.sh [tunnel-name-or-id]
#
# The token needs read access to Tunnels, DNS, R2 and the zone's Cache Rules
# and WAF rulesets (the README's Terraform token, with its two ruleset
# scopes).
# =============================================================================
set -euo pipefail

: "${CLOUDFLARE_API_TOKEN:?set CLOUDFLARE_API_TOKEN}"
: "${CLOUDFLARE_ACCOUNT_ID:?set CLOUDFLARE_ACCOUNT_ID}"
: "${CLOUDFLARE_ZONE_ID:?set CLOUDFLARE_ZONE_ID}"
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

API=https://api.cloudflare.com/client/v4
WANT="${1:-}"

# The token goes to curl as a header file on a pipe, never in argv, where
# other local users could read it from `ps`. Prints the JSON body on
# success; fails loudly on anything else, so a 403 never reads as "none".
get() {
  local out code body
  out=$(curl -sS -w '\n%{http_code}' \
    -H @<(printf 'Authorization: Bearer %s\n' "$CLOUDFLARE_API_TOKEN") \
    "${API}$1") || { echo "GET $1 failed" >&2; return 1; }
  code=${out##*$'\n'}
  body=${out%$'\n'*}
  if [ "$code" = "404" ]; then
    return 4
  fi
  if [ "$code" != "200" ] || [ "$(jq -r '.success' <<<"$body")" != "true" ]; then
    echo "GET $1: HTTP ${code} $(jq -c '.errors? // empty' <<<"$body" 2>/dev/null)" >&2
    exit 1
  fi
  printf '%s' "$body"
}

echo "== Tunnels"
tunnels=$(get "/accounts/${CLOUDFLARE_ACCOUNT_ID}/cfd_tunnel?is_deleted=false&per_page=100")
jq -r '.result[] | "  \(.id)  \(.name)  \(.status)  config_src=\(.remote_config // false | if . then "cloudflare" else "local" end)"' <<<"$tunnels"

if [ -n "$WANT" ]; then
  tunnel=$(jq -c --arg w "$WANT" '[.result[] | select(.id == $w or .name == $w)][0] // empty' <<<"$tunnels")
else
  tunnel=$(jq -c 'if (.result | length) == 1 then .result[0] else empty end' <<<"$tunnels")
fi
if [ -z "$tunnel" ]; then
  echo "Pass the tunnel's name or id as the first argument." >&2
  exit 1
fi
TID=$(jq -r '.id' <<<"$tunnel")
TNAME=$(jq -r '.name' <<<"$tunnel")

echo
echo "== Routes of ${TNAME} (${TID}), in order"
config=$(get "/accounts/${CLOUDFLARE_ACCOUNT_ID}/cfd_tunnel/${TID}/configurations")
jq -r '.result.config.ingress[]? | "  \(.hostname // "*")  path=\(.path // "-")  -> \(.service)  originRequest=\(.originRequest // {} | tostring)"' <<<"$config"
echo "  rest of the config (warp-routing → tunnel_warp_routing):"
jq -c '.result.config // {} | del(.ingress)' <<<"$config" | sed 's/^/    /'

echo
echo "== DNS records pointing at the tunnel"
records=$(get "/zones/${CLOUDFLARE_ZONE_ID}/dns_records?type=CNAME&content=${TID}.cfargotunnel.com&per_page=100")
jq -r '.result[] | "  \(.id)  \(.name)  proxied=\(.proxied)"' <<<"$records"

echo
echo "== Zone rulesets this Terraform would own"
for phase in http_request_cache_settings http_request_firewall_custom; do
  set +e
  rs=$(get "/zones/${CLOUDFLARE_ZONE_ID}/rulesets/phases/${phase}/entrypoint")
  status=$?
  set -e
  if [ "$status" -eq 4 ]; then
    echo "  ${phase}: none"
  elif [ "$status" -ne 0 ]; then
    echo "  ${phase}: could not read (see above) — the token needs this scope" >&2
    exit 1
  else
    jq -r --arg p "$phase" '"  \($p): \(.result.id)  name=\(.result.name)  rules: \([.result.rules[]? | (.description // .expression)] | join("; "))"' <<<"$rs"
  fi
done

echo
echo "== Other things a first apply would create (import or disable them)"
echo "  R2 buckets (enable_r2):"
set +e
r2=$(get "/accounts/${CLOUDFLARE_ACCOUNT_ID}/r2/buckets")
status=$?
set -e
if [ "$status" -eq 0 ]; then
  jq -r '.result.buckets[]? | "    \(.name)"' <<<"$r2"
else
  echo "    could not read (see above): check by hand before enabling enable_r2"
fi
echo "  DNS records named app* (enable_frontend):"
apps=$(get "/zones/${CLOUDFLARE_ZONE_ID}/dns_records?per_page=100&name.startswith=app")
jq -r '.result[] | "    \(.id)  \(.name)  \(.type) -> \(.content)"' <<<"$apps"

echo
echo "== For environments/prod.tfvars (check every route above is accounted for)"
echo "tunnel_name      = \"${TNAME}\""
echo "import_tunnel_id = \"${TID}\""
echo "import_dns_record_ids = {"
jq -r '.result[] | "  # \(.name)\n  <api|auth|assets> = \"\(.id)\""' <<<"$records"
echo "}"
