// Copyright 2026 Chainguard, Inc.
// SPDX-License-Identifier: Apache-2.0

// Test fixture for check.sh: a caller that passes one wildcard policy input
// as a value known only at apply, chosen by var.apply_time. Each such value
// is one the policy rejects, so a plan that succeeds has planned a binding
// the policy would refuse only at apply.

terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
  }
}

// check.sh plans with no network, so the token is never sent.
provider "google" {
  project      = "fixture-project"
  access_token = "fixture-token"
}

variable "apply_time" {
  description = "A key of local.cases: the input passed as an apply-time value, or none."
  type        = string
}

// terraform_data's output is unknown until the resource is created.
resource "terraform_data" "apply_time" {
  input = {
    blank         = ""
    glob_ref      = "refs/heads/*"
    ref_pinned    = ".github/workflows/x.yaml@refs/heads/main"
    justification = "#0: fixture"
  }
}

locals {
  at = terraform_data.apply_time.output

  pinned = {
    refspec      = "refs/heads/main"
    workflow_ref = ".github/workflows/x.yaml"
  }

  cases = {
    # Every input known: the plan must succeed.
    none = {
      refspec                = "*"
      workflow_ref           = local.pinned.workflow_ref
      wildcard_justification = "#0: fixture"
      additional_federations = []
    }
    # A wildcard with a blank justification.
    justification = {
      refspec                = "*"
      workflow_ref           = local.pinned.workflow_ref
      wildcard_justification = tostring(local.at.blank)
      additional_federations = []
    }
    # A known "*" workflow_ref with a glob refspec.
    refspec = {
      refspec                = tostring(local.at.glob_ref)
      workflow_ref           = "*"
      wildcard_justification = "#0: fixture"
      additional_federations = []
    }
    # A known "*" refspec with an @ref workflow_ref.
    workflow_ref = {
      refspec                = "*"
      workflow_ref           = tostring(local.at.ref_pinned)
      wildcard_justification = "#0: fixture"
      additional_federations = []
    }
    # Pinned selectors with a justification, which is stale.
    stale_justification = {
      refspec                = local.pinned.refspec
      workflow_ref           = local.pinned.workflow_ref
      wildcard_justification = tostring(local.at.justification)
      additional_federations = []
    }
    # Pinned selectors and an additional federation with a glob refspec.
    additional_refspec = {
      refspec                = local.pinned.refspec
      workflow_ref           = local.pinned.workflow_ref
      wildcard_justification = ""
      additional_federations = [{ refspec = tostring(local.at.glob_ref), workflow_ref = local.pinned.workflow_ref }]
    }
    # Pinned selectors and an additional federation with an @ref workflow_ref.
    additional_workflow_ref = {
      refspec                = local.pinned.refspec
      workflow_ref           = local.pinned.workflow_ref
      wildcard_justification = ""
      additional_federations = [{ refspec = local.pinned.refspec, workflow_ref = tostring(local.at.ref_pinned) }]
    }
  }
}

module "gsa" {
  source = "../.."

  project_id = "fixture-project"
  name       = "fixture-sa"
  wif-pool   = "projects/123/locations/global/workloadIdentityPools/fixture"
  repository = "chainguard-dev/fixture"

  refspec                = local.cases[var.apply_time].refspec
  workflow_ref           = local.cases[var.apply_time].workflow_ref
  wildcard_justification = local.cases[var.apply_time].wildcard_justification
  additional_federations = local.cases[var.apply_time].additional_federations
}
