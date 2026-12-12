# =============================================================================
# OPUSPOPULI Cloudflare Infrastructure
# =============================================================================
#
# Zero-AWS infrastructure for Opus Populi. Cloudflare handles the public edge
# (tunnel, DNS, CDN, Pages, R2), Supabase provides managed Postgres, and a
# Mac Studio M4 Max runs all compute locally.
#
# Multi-environment via Terraform workspaces:
#   terraform workspace new uat
#   terraform workspace select uat
#   terraform apply -var-file=environments/uat.tfvars
#
# Environments:
#   dev  — No cloud resources (fully local docker-compose)
#   uat  — Cloudflare Tunnel + Supabase free tier
#   prod — Full stack: Tunnel + Pages + R2 + Supabase Pro
#
# =============================================================================

terraform {
  required_version = ">= 1.0"

  # ---------------------------------------------------------------------------
  # Remote State — Terraform Cloud (free tier)
  # ---------------------------------------------------------------------------
  # Provides remote state storage, locking, encryption, and run history.
  # No AWS resources required.
  #
  # Setup:
  #   1. Create a Terraform Cloud account at https://app.terraform.io
  #   2. Create an organization (e.g., "opuspopuli")
  #   3. Run: terraform login
  #   4. Run: terraform init   (migrates local state to Terraform Cloud)
  #
  # Workspace mapping uses Terraform workspaces (dev, uat, prod) mapped to
  # Terraform Cloud workspaces prefixed with "opuspopuli-".
  # ---------------------------------------------------------------------------
  # Cloud block accepts TF_CLOUD_ORGANIZATION env var as override (each
  # region operator sets it to their own TFC org). Kept un-hardcoded so the
  # central Terraform code is region-portable.
  cloud {
    workspaces {
      tags = ["opuspopuli", "cloudflare"]
    }
  }

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

# -----------------------------------------------------------------------------
# Local values — workspace-aware naming
# -----------------------------------------------------------------------------

locals {
  environment = terraform.workspace
  name_prefix = "${var.project}-${local.environment}"

  # Only prod gets the bare subdomain; other envs get prefixed
  api_subdomain = local.environment == "prod" ? var.api_subdomain : "${local.environment}-${var.api_subdomain}"
  app_subdomain = local.environment == "prod" ? var.app_subdomain : "${local.environment}-${var.app_subdomain}"

  assets_subdomain = local.environment == "prod" ? var.assets_subdomain : "${local.environment}-${var.assets_subdomain}"
  auth_subdomain   = local.environment == "prod" ? var.auth_subdomain : "${local.environment}-${var.auth_subdomain}"

  api_hostname    = "${local.api_subdomain}.${var.domain_name}"
  app_hostname    = "${local.app_subdomain}.${var.domain_name}"
  assets_hostname = "${local.assets_subdomain}.${var.domain_name}"
  auth_hostname   = "${local.auth_subdomain}.${var.domain_name}"

  # The shapes host exists only when the tunnel does: it is the same tunnel.
  shapes_assets = var.enable_tunnel && var.enable_shapes_assets

  # The one path the assets host serves: Supabase Storage's public-object
  # route for the `shapes` bucket, and nothing else of Kong's.
  shapes_path = "/storage/v1/object/public/shapes/"

  # The zone rulesets that serve it (assets.tf) need both the host and the
  # one workspace allowed to own the zone's rulesets.
  shapes_rulesets = var.manage_zone_rulesets && (local.shapes_assets || length(var.additional_assets_hostnames) > 0)

  # Every assets host the zone's rulesets guard, as a ruleset-expression set.
  assets_hosts      = distinct(concat(local.shapes_assets ? [local.assets_hostname] : [], var.additional_assets_hostnames))
  assets_hosts_expr = join(" ", [for h in local.assets_hosts : "\"${h}\""])

  # The zone's one rate limiting rule (ratelimit.tf): only in the workspace
  # that owns the zone's rulesets, and only while a limit is set.
  civic_record_rate_limit = var.manage_zone_rulesets && var.civic_record_rate_limit > 0
}