# The settings of the tailnet: who can reach what, and where names are looked up. See README.md.
terraform {
  required_version = ">= 1.7.0"

  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.24"
    }
  }
}

# Reads the access token from TAILSCALE_API_KEY
provider "tailscale" {}

variable "owner" {
  description = "Your Tailscale login, which keeps access to everything"
  type        = string
}

locals {
  domain = "homecloud.internal"
  # The DNS server of the cluster. The same as in cluster/helm/networking/values.yaml
  cluster_dns = "10.43.0.10"
}

# ------------------------------------------------------------------------------
# Who can reach what
# ------------------------------------------------------------------------------
# Tailscale runs the tests at the end of the file first, and refuses a policy that would lock you out
resource "tailscale_acl" "policy" {
  acl = templatefile("${path.module}/policy.hujson", { owner = var.owner })
}

# ------------------------------------------------------------------------------
# Names
# ------------------------------------------------------------------------------
resource "tailscale_dns_preferences" "this" {
  magic_dns = true # So that http://vm works without the cluster
}

resource "tailscale_dns_split_nameservers" "cluster" {
  domain      = local.domain
  nameservers = [local.cluster_dns]
}

# ------------------------------------------------------------------------------
# Sign-ins
# ------------------------------------------------------------------------------
# How long a phone or computer stays signed in. Those with a tag never expire
resource "tailscale_tailnet_settings" "this" {
  devices_key_duration_days = 180
}

# ------------------------------------------------------------------------------
# What exists already
# ------------------------------------------------------------------------------
# So that the first "terraform plan" shows how the live settings differ from these files, instead of
# replacing them unseen. They do nothing after that
import {
  to = tailscale_acl.policy
  id = "acl"
}

import {
  to = tailscale_dns_preferences.this
  id = "dns_preferences"
}

import {
  to = tailscale_dns_split_nameservers.cluster
  id = "homecloud.internal"
}

import {
  to = tailscale_tailnet_settings.this
  id = "tailnet_settings"
}
