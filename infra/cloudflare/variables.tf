# =============================================================================
# Variables
# =============================================================================

# -----------------------------------------------------------------------------
# Cloudflare Account
# -----------------------------------------------------------------------------

variable "cloudflare_api_token" {
  description = "Cloudflare API token with Zone and Account permissions"
  type        = string
  sensitive   = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID"
  type        = string
}

variable "cloudflare_zone_id" {
  description = "Cloudflare zone ID for the domain"
  type        = string
}

# -----------------------------------------------------------------------------
# Project
# -----------------------------------------------------------------------------

variable "project" {
  description = "Project name, used for resource naming"
  type        = string
  default     = "opuspopuli"
}

variable "domain_name" {
  description = "Base domain name (e.g., opuspopuli.org)"
  type        = string
}

variable "api_subdomain" {
  description = "Subdomain for the API tunnel (e.g., 'api' → api.opuspopuli.org)"
  type        = string
  default     = "api"
}

variable "app_subdomain" {
  description = "Subdomain for the frontend Pages project (e.g., 'app' → app.opuspopuli.org)"
  type        = string
  default     = "app"
}

# -----------------------------------------------------------------------------
# Feature Toggles (per-environment via tfvars)
# -----------------------------------------------------------------------------

variable "enable_tunnel" {
  description = "Create a Cloudflare Tunnel for API access to the Mac Studio"
  type        = bool
  default     = false
}

variable "enable_frontend" {
  description = "Create DNS records for the Next.js frontend (deployed to Workers via wrangler)"
  type        = bool
  default     = false
}

variable "enable_r2" {
  description = "Create R2 object storage buckets"
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# Tunnel Configuration
# -----------------------------------------------------------------------------

variable "tunnel_api_origin" {
  description = "In-network origin hostname the tunnel routes to (the API Gateway service name on opuspopuli-network, reached by cloudflared over the docker network)"
  type        = string
  default     = "api"
}

variable "tunnel_api_port" {
  description = "Port the NestJS API Gateway listens on inside opuspopuli-network"
  type        = number
  default     = 8080
}

# -----------------------------------------------------------------------------
# Public map shapes (opuspopuli#1498)
# -----------------------------------------------------------------------------

variable "enable_shapes_assets" {
  description = "Serve the region's published map shapes from this node's Supabase Storage through the tunnel, cached at Cloudflare's edge. Requires enable_tunnel."
  type        = bool
  default     = false
}

variable "assets_subdomain" {
  description = "Subdomain for public static assets (e.g., 'assets' → assets.opuspopuli.org)"
  type        = string
  default     = "assets"
}

variable "tunnel_kong_origin" {
  description = "In-network hostname of Kong, which fronts Supabase Auth, Storage and REST on opuspopuli-network (the container name, as docs/public-launch.md uses)"
  type        = string
  default     = "opuspopuli-supabase-kong"
}

variable "tunnel_kong_port" {
  description = "Port Kong listens on inside opuspopuli-network"
  type        = number
  default     = 8000
}

variable "enable_auth_route" {
  description = "Route auth-<region> to Kong through the tunnel. Every public node needs it (docs/public-launch.md); declared so an apply can't delete it."
  type        = bool
  default     = true
}

variable "auth_subdomain" {
  description = "Subdomain for Supabase through Kong (e.g. 'auth-us-ca' → auth-us-ca.opuspopuli.org)"
  type        = string
  default     = "auth"
}

variable "manage_zone_rulesets" {
  description = "Own this zone's cache and custom-firewall rulesets (assets.tf). A zone has ONE ruleset per phase: exactly one workspace on a zone may set this, and several regions sharing a zone must share that one."
  type        = bool
  default     = false
}

variable "additional_assets_hostnames" {
  description = "Other regions' assets hosts on this zone, guarded by this workspace's rulesets (only where manage_zone_rulesets is set)."
  type        = list(string)
  default     = []
}

variable "assets_guarded_elsewhere" {
  description = "This zone's rulesets are owned by another workspace, which lists this node's assets host in its additional_assets_hostnames."
  type        = bool
  default     = false
}

variable "tunnel_warp_routing" {
  description = "The tunnel's WARP routing setting. Every apply writes it, so an adopted tunnel must state what it already has (scripts/cloudflare-inventory.sh prints it)."
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# Adopting an existing node (import.tf)
# -----------------------------------------------------------------------------

variable "tunnel_name" {
  description = "The existing tunnel's exact name when importing one (a different name would replace it). Empty: <project>-<environment>."
  type        = string
  default     = ""
}

variable "import_tunnel_id" {
  description = "ID of an existing tunnel to adopt instead of creating one (scripts/cloudflare-inventory.sh prints it). Empty: create."
  type        = string
  default     = ""
}

variable "import_dns_record_ids" {
  description = "IDs of existing DNS records to adopt, by role: any of api, auth, assets."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k in keys(var.import_dns_record_ids) : contains(["api", "auth", "assets"], k)])
    error_message = "import_dns_record_ids keys must be api, auth or assets."
  }
}

variable "cache_ruleset_name" {
  description = "Name of the zone's cache ruleset. An adopted one must keep its existing name: a different name replaces it. Empty: <project>-<env> cache."
  type        = string
  default     = ""
}

variable "firewall_ruleset_name" {
  description = "Name of the zone's custom-firewall ruleset, as cache_ruleset_name. Empty: <project>-<env> firewall."
  type        = string
  default     = ""
}

variable "ratelimit_ruleset_name" {
  description = "Name of the zone's rate limiting ruleset, as cache_ruleset_name. Empty: <project>-<env> rate limit."
  type        = string
  default     = ""
}

variable "civic_record_rate_limit" {
  description = "Civic-record detail pages (/region/<kind>/<id>) one address may request in 10 seconds before it is blocked for 10 seconds (ratelimit.tf). Set well above reading speed. 0: no rule."
  type        = number
  default     = 30

  validation {
    condition     = var.civic_record_rate_limit >= 0 && floor(var.civic_record_rate_limit) == var.civic_record_rate_limit
    error_message = "civic_record_rate_limit must be a whole number, 0 or more."
  }
}

variable "import_rulesets" {
  description = "IDs of this zone's existing rulesets to adopt, by phase: cache (http_request_cache_settings), firewall (http_request_firewall_custom) and/or ratelimit (http_ratelimit). Their rules are REPLACED by assets.tf's and ratelimit.tf's — fold any you need into them first."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k in keys(var.import_rulesets) : contains(["cache", "firewall", "ratelimit"], k)])
    error_message = "import_rulesets keys must be cache, firewall or ratelimit."
  }
}

# -----------------------------------------------------------------------------
# Frontend Configuration
# -----------------------------------------------------------------------------

variable "frontend_worker_subdomain" {
  description = "Workers subdomain for the frontend (used for DNS CNAME if no custom domain)"
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# R2 Configuration
# -----------------------------------------------------------------------------

variable "r2_location_hint" {
  description = "R2 bucket location hint (closest region)"
  type        = string
  default     = "WNAM"
}