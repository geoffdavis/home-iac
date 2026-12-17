# Google Cloud: the project behind Home Assistant's Google Calendar
# integration (the family calendar), owned by the personal Google account.
#
# OpenTofu manages the project, the Calendar API, and the Workload Identity
# Federation that lets digger_workflow.yml authenticate to Google without a
# stored key. It CANNOT manage the OAuth consent screen ("Google Auth
# Platform" branding/audience) or the OAuth client: Google shut down the IAP
# OAuth Admin API behind google_iap_brand/google_iap_client and offers no
# other API for them. Those stay manual; the steps, and where the client ID
# and secret live, are in docs/google-calendar-oauth.md.
#
# Bootstrap (once, from a workstation): CI can only authenticate after the
# pool, provider and service account below exist. See
# docs/google-calendar-oauth.md, "Bootstrap".

provider "google" {
  project = var.google_project_id
}

# The project existed before this config (created in the Cloud console), so
# it is imported, not created.
import {
  to = google_project.home_assistant
  id = var.google_project_id
}

resource "google_project" "home_assistant" {
  project_id = var.google_project_id
  # The project predates this config (it also carries a Firebase label from
  # an earlier Home Assistant notifications setup), so other things may live
  # in it: the name is its existing one, and nothing here replaces its IAM.
  name = "Home Assistant Notifications"

  # Never let a destroy or a replacement delete the project: a deleted
  # project ID can't be reused, and the OAuth client in it can't be
  # recreated from code.
  deletion_policy = "PREVENT"

  # No billing is needed for the Calendar API. Ignore whatever billing the
  # project has so a plan never tries to detach it.
  lifecycle {
    ignore_changes = [billing_account]
  }
}

locals {
  google_services = toset([
    "calendar-json.googleapis.com", # Google Calendar API, used by Home Assistant
    # Workload Identity Federation for CI:
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    # Read by the provider itself when managing the project and its APIs:
    "cloudresourcemanager.googleapis.com",
    "serviceusage.googleapis.com",
  ])
}

# The Calendar API was enabled in the console; enabling an already-enabled
# API is a no-op, so no import is needed for it or the others.
resource "google_project_service" "enabled" {
  for_each = local.google_services

  project = google_project.home_assistant.project_id
  service = each.value

  # Turning an API off on destroy would break Home Assistant (or CI)
  # silently; leave them on.
  disable_on_destroy = false
}

# --- Workload Identity Federation for digger_workflow.yml -------------------
# Mirrors github-oidc.tf on the AWS side: GitHub's OIDC token for this repo is
# exchanged for short-lived credentials of the service account below.

resource "google_iam_workload_identity_pool" "github_actions" {
  project                   = google_project.home_assistant.project_id
  workload_identity_pool_id = "github-actions"
  display_name              = "GitHub Actions"
  description               = "OIDC federation for home-iac's Digger workflow"

  depends_on = [google_project_service.enabled]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = google_project.home_assistant.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github_actions.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub"

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }

  # Only tokens issued to this repository are accepted at all (same scope as
  # the AWS role's "repo:geoffdavis/home-iac:*").
  attribute_condition = "assertion.repository == \"geoffdavis/home-iac\""

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "github_actions_digger" {
  project      = google_project.home_assistant.project_id
  account_id   = "github-actions-digger"
  display_name = "home-iac Digger (GitHub Actions)"
  description  = "Impersonated by digger_workflow.yml via Workload Identity Federation to run OpenTofu against this project"
}

resource "google_service_account_iam_member" "github_actions_digger_wif" {
  service_account_id = google_service_account.github_actions_digger.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github_actions.name}/attribute.repository/geoffdavis/home-iac"
}

# What CI needs to plan and apply exactly the resources in this file:
# read the project, toggle APIs, and manage the pool, the service account and
# their IAM. Additive members only; nothing here replaces the project's
# existing IAM policy. Extend this list when adding a new Google resource
# type, the same way github-oidc.tf's AWS policy is extended.
locals {
  github_actions_digger_roles = toset([
    "roles/browser",                         # read the project
    "roles/serviceusage.serviceUsageAdmin",  # google_project_service
    "roles/iam.workloadIdentityPoolAdmin",   # pool and provider
    "roles/iam.serviceAccountAdmin",         # this service account and its IAM
    "roles/resourcemanager.projectIamAdmin", # the role grants below
  ])
}

resource "google_project_iam_member" "github_actions_digger" {
  for_each = local.github_actions_digger_roles

  project = google_project.home_assistant.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.github_actions_digger.email}"
}

# Set these as repo Actions variables after the bootstrap apply:
#   GCP_WIF_PROVIDER = google_workload_identity_provider
#   GCP_DIGGER_SA    = google_github_actions_digger_service_account
output "google_workload_identity_provider" {
  description = "Full provider name for digger_workflow.yml's google-workload-identity-provider"
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "google_github_actions_digger_service_account" {
  description = "Service account email for digger_workflow.yml's google-service-account"
  value       = google_service_account.github_actions_digger.email
}
