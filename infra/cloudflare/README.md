# Cloudflare Infrastructure (Terraform)

Terraform configuration for the Opus Populi edge infrastructure. Cloudflare handles public ingress, DNS, CDN, frontend hosting, and object storage — the compute node (Mac Studio or cloud VM) never exposes inbound ports.

## What This Provisions

| Resource | Description | Environments |
|----------|-------------|--------------|
| **Tunnel** | Encrypted outbound-only connection from compute node to Cloudflare edge | uat, prod |
| **DNS** | CNAME records for `api.*` (tunnel) and `app.*` (Workers frontend) | uat, prod |
| **R2 Buckets** | S3-compatible object storage (documents, transcripts, scraped data) | prod |
| **Workers/Pages** | DNS routing for the Next.js frontend deployed via `@opennextjs/cloudflare` | prod |
| **Shapes assets** | `assets-<region>` on the same tunnel, serving only the public `shapes` bucket from the node's Supabase Storage, edge-cached and read-only (opuspopuli#1498) | prod (opt-in) |

The dev environment creates no cloud resources — everything runs locally via `docker-compose.yml`.

## Prerequisites

1. **Cloudflare account** (free plan is sufficient)
2. **Domain** added to Cloudflare with nameservers updated at your registrar
3. **API token** with these permissions:
   - Zone > Zone > Read
   - Zone > DNS > Edit
   - Account > Cloudflare Tunnel > Edit
   - Account > R2 > Edit (prod only)
   - Zone > Cache Rules > Edit and Zone > Zone WAF > Edit — only where
     `manage_zone_rulesets` is set (the published map shapes' cache and guard,
     and the civic-record rate limit)
4. **Terraform** >= 1.7 installed (`import` blocks with `for_each`; CI uses 1.10)
5. **Terraform Cloud account** (free tier — up to 500 managed resources)

### Gather Your IDs

From the Cloudflare dashboard:
- **Account ID**: Overview page (right sidebar)
- **Zone ID**: Domain overview page (right sidebar)

## Terraform Cloud Setup

State is stored remotely in [Terraform Cloud](https://app.terraform.io) with locking, encryption, and run history. No AWS resources required.

```bash
# 1. Create a free Terraform Cloud account at https://app.terraform.io
# 2. Create an organization named "opuspopuli"
# 3. Log in from CLI
terraform login

# 4. Initialize — this migrates local state to Terraform Cloud
cd infra/cloudflare
terraform init
```

In Terraform Cloud, create workspaces tagged with `opuspopuli` and `cloudflare` for each environment (e.g., `opuspopuli-prod`, `opuspopuli-uat`). Set variables in each workspace:

| Variable | Category | Sensitive |
|----------|----------|-----------|
| `cloudflare_api_token` | Terraform | Yes |
| `cloudflare_account_id` | Terraform | No |
| `cloudflare_zone_id` | Terraform | No |
| `domain_name` | Terraform | No |

## Quick Start

```bash
cd infra/cloudflare

# Initialize (connects to Terraform Cloud)
terraform init

# Apply with environment-specific variables
terraform apply -var-file=environments/prod.tfvars
```

> **Tip:** Sensitive variables (API tokens) should be set in Terraform Cloud workspace settings rather than passed on the command line or stored in local files.

## Environments

| Workspace | Cost | What's Created | tfvars |
|-----------|------|----------------|--------|
| `dev` | $0 | Nothing (fully local) | `environments/dev.tfvars` |
| `uat` | ~$0 | Tunnel only (`uat-api.yourdomain.org`) | `environments/uat.tfvars` |
| `prod` | ~$0* | Tunnel + DNS + R2 buckets | `environments/prod.tfvars` |

*Cloudflare free plan covers tunnel, DNS, Workers, and 10 GB R2. Total infrastructure cost is dominated by Supabase ($0-25/mo) and hosting/electricity.

Feature toggles in each tfvars:

```hcl
enable_tunnel   = true   # Cloudflare Tunnel for API access
enable_frontend = true   # DNS record for Workers frontend
enable_r2       = true   # R2 object storage buckets
```

Non-prod environments get prefixed subdomains automatically (e.g., `uat-api.yourdomain.org`).

## Key Outputs

After `terraform apply`, retrieve outputs:

```bash
# Tunnel token (required for docker-compose-prod.yml)
terraform output -raw tunnel_token

# Public API URL
terraform output api_url

# Post-apply instructions
terraform output next_steps
```

Add the `tunnel_token` to your `.env.production` as `TUNNEL_TOKEN`, then start the production stack:

```bash
docker compose -f docker-compose-prod.yml up -d --build
```

## Adopting an existing node

A node bootstrapped before Terraform managed it already has a tunnel, its
routes (`api-<region>`, `auth-<region>`) and their DNS records. **Do not
apply against it as if it were new.** That creates a second tunnel the
Studio's cloudflared doesn't run, and `cloudflare_zero_trust_tunnel_cloudflared_config`
owns the tunnel's routes *whole*, so any route it doesn't list is deleted.

Import instead:

1. Run the read-only inventory, which prints the tunnel, its routes, the DNS
   records pointing at it and any zone rulesets:
   ```bash
   CLOUDFLARE_API_TOKEN=... CLOUDFLARE_ACCOUNT_ID=... CLOUDFLARE_ZONE_ID=... \
     scripts/cloudflare-inventory.sh <tunnel name or id>
   ```
2. In `environments/prod.tfvars`, set `tunnel_name`, `import_tunnel_id` and
   `import_dns_record_ids` from it, and set the subdomains so every route it
   printed is declared (`api_subdomain`, `auth_subdomain`, and the Kong and
   gateway origins). A route it printed that this config doesn't declare
   will be deleted.
3. Check the Terraform Cloud workspace has no state yet (`terraform state
   list`). An address already in state can't be imported over.
4. Open the PR, and read its plan comment before merging — **merging applies**.
   It must show:
   - the tunnel, its config and the records as **imported**;
   - **no `replace` and no `destroy`**, anywhere. A replaced tunnel is a
     deleted tunnel: the Studio's connector stops and every host on it with it;
   - in-place updates only of the expected kind: the tunnel config gaining
     the new route, `warp_routing` written as `tunnel_warp_routing` says, and
     `origin_request` settings the provider fills with cloudflared's own
     defaults; records gaining their `comment`;
   - every route the inventory printed, unchanged in hostname, path and
     service, and in the same order;
   - new resources only for what's being added (the assets record, the
     rulesets, `random_id.tunnel_secret`).

   Anything else means a value above doesn't match what exists: fix it,
   don't merge. Leave `enable_r2` and `enable_frontend` off unless the
   inventory shows those resources don't exist yet (or import them).

`name`, `secret` and `config_src` each force a new tunnel when they change.
`tunnel_name` matches the name; `secret` and `config_src` are set at creation
only and ignored afterwards, because neither can be read back from an
imported tunnel.

## Published map shapes

With `enable_shapes_assets = true` the region worker's published shapes are
public at `terraform output shapes_url`. Set that as the frontend's
`NEXT_PUBLIC_SHAPES_URL` (repository variable `US_CA_SHAPES_URL` for this
node) and rebuild the Worker.

The assets host routes only `/storage/v1/object/public/shapes/` to Kong; any
other path is a 404 from the tunnel. cloudflared appears to match the path as sent, and
Kong resolves `..` after, so the firewall rule in `assets.tf` also refuses
any path not already in normal form. Versioned files are cached at the edge
for as long as the origin allows (a year), the manifest for a minute, with
query strings ignored. While the Studio is unreachable the manifest can't be
revalidated, so the map is missing until it returns; the pages still load.

The cache and firewall rulesets are zone-wide, and a zone has one per phase,
so they're created only where `manage_zone_rulesets = true`: one workspace
per zone. That workspace guards every region's assets host on the zone:
list the others in `additional_assets_hostnames`, and set
`assets_guarded_elsewhere = true` in their workspaces. A node can't publish
an assets host nobody guards: the plan refuses it. An existing dashboard-made
ruleset is adopted with `import_rulesets` **and its existing name**
(`cache_ruleset_name` / `firewall_ruleset_name`), since a different name
replaces it; its rules are replaced by `assets.tf`'s.

Check after applying:
```bash
curl -sI https://<assets host>/storage/v1/object/public/shapes/manifest.json   # 200, max-age=60
curl -sI --path-as-is "https://<assets host>/storage/v1/object/public/shapes/../../../auth/v1/health"   # 403
```

## Civic-record rate limit (`ratelimit.tf`, opuspopuli#1456)

Each civic-record detail page (`/region/<kind>/<id>`) reads the gateway once
from the frontend Worker for its metadata, and a random id misses the edge
cache every time. So the zone's one rate limiting rule blocks an address for
ten seconds once it asks for more than `civic_record_rate_limit` (default 30)
of those pages in ten seconds. Verified crawlers are exempt.

It's zone-wide, like the rulesets above, so it lives in the workspace with
`manage_zone_rulesets = true`. The free plan allows one such rule, a
ten-second period and block, and a path-only expression, so it covers
`/region/*/*` on every host of the zone; only the frontend serves those
paths. Set `civic_record_rate_limit = 0` to remove it. A dashboard-made rate
limiting ruleset is adopted with `import_rulesets = { ratelimit = "<id>" }`
and `ratelimit_ruleset_name`.

Check after applying (expect 403s once past the limit):
```bash
for i in $(seq 1 40); do curl -s -o /dev/null -w '%{http_code} ' "https://<app host>/region/bills/00000000-0000-4000-8000-$(printf %012d $i)"; done
```

## Variables Reference

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `cloudflare_api_token` | Yes | — | API token (sensitive) |
| `cloudflare_account_id` | Yes | — | Cloudflare account ID |
| `cloudflare_zone_id` | Yes | — | Cloudflare zone ID |
| `domain_name` | Yes | — | Base domain (e.g., `opuspopuli.org`) |
| `project` | No | `opuspopuli` | Resource naming prefix |
| `api_subdomain` | No | `api` | API subdomain |
| `app_subdomain` | No | `app` | Frontend subdomain |
| `enable_tunnel` | No | `false` | Create Cloudflare Tunnel |
| `enable_frontend` | No | `false` | Create frontend DNS record |
| `enable_r2` | No | `false` | Create R2 storage buckets |
| `tunnel_api_port` | No | `8080` | Local API Gateway port |
| `r2_location_hint` | No | `WNAM` | R2 bucket region hint |
| `enable_shapes_assets` | No | `false` | Serve published map shapes on `assets.*` (needs `enable_tunnel`) |
| `assets_subdomain` | No | `assets` | Assets subdomain |
| `enable_auth_route` | No | `true` | Route `auth-<region>` to Kong through the tunnel |
| `auth_subdomain` | No | `auth` | Auth subdomain (e.g. `auth-us-ca`) |
| `tunnel_kong_origin` | No | `opuspopuli-supabase-kong` | In-network host of Kong |
| `tunnel_kong_port` | No | `8000` | Kong's in-network port |
| `manage_zone_rulesets` | No | `false` | Own the zone's cache and custom-firewall rulesets (one workspace per zone) |
| `tunnel_name` | No | `<project>-<env>` | Existing tunnel's exact name, when importing |
| `import_tunnel_id` | No | `""` | Adopt this existing tunnel (and its routes) |
| `import_dns_record_ids` | No | `{}` | Adopt existing DNS records, by role: `api`, `auth`, `assets` |
| `import_rulesets` | No | `{}` | Adopt existing zone rulesets, by phase: `cache`, `firewall`, `ratelimit` |
| `cache_ruleset_name` / `firewall_ruleset_name` / `ratelimit_ruleset_name` | No | `<project>-<env> cache/firewall/rate limit` | An adopted ruleset's existing name |
| `civic_record_rate_limit` | No | `30` | Civic-record detail pages per address per 10 s before a 10 s block; `0` for no rule |
| `additional_assets_hostnames` | No | `[]` | Other regions' assets hosts this workspace's rulesets guard |
| `assets_guarded_elsewhere` | No | `false` | Another workspace's rulesets guard this node's assets host |
| `tunnel_warp_routing` | No | `false` | The tunnel's WARP routing setting (an adopted tunnel's, as it is) |

## File Structure

```
infra/cloudflare/
├── main.tf          # Provider config, Terraform Cloud backend, workspace-aware naming
├── variables.tf     # Input variables
├── outputs.tf       # Tunnel token, URLs, next steps
├── tunnel.tf        # Cloudflare Tunnel + ingress rules
├── dns.tf           # DNS CNAME records
├── r2.tf            # R2 object storage buckets
├── assets.tf        # Edge cache + request guard for published map shapes
├── import.tf        # Adopting an existing node's tunnel, routes and records
├── pages.tf         # Workers frontend notes (deployed via wrangler)
└── environments/
    ├── dev.tfvars   # No cloud resources
    ├── uat.tfvars   # Tunnel only
    └── prod.tfvars  # Full stack
```

## Customization

### Using a Different Domain

Set `domain_name` in your tfvars or via `-var`:

```bash
terraform apply -var-file=environments/prod.tfvars -var="domain_name=mycivicdata.org"
```

### Skipping Cloudflare (Cloud VM with Nginx)

If deploying to a cloud VM with a static IP, you don't need Terraform at all. Use Nginx + Let's Encrypt as your reverse proxy. See the [Deployment Guide — Cloud VM Adaptation](../../docs/guides/deployment.md#12-adapting-for-cloud-vms).

### Legacy AWS Infrastructure

The `infra/aws-legacy/` directory contains the previous AWS-based infrastructure (deprecated). It is preserved for reference but is not maintained.

## Related Documentation

- [Deployment Guide](../../docs/guides/deployment.md) — Full step-by-step deployment walkthrough
- [Deployment Architecture](../../docs/architecture/deployment.md) — Topology, networking, cost model
- [Docker Setup](../../docs/guides/docker-setup.md) — Development Docker Compose configuration
