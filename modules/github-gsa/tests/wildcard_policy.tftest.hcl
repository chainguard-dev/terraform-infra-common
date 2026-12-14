# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Wildcard policy. These rules are variable validations, so each rejected shape
# expects the validation of the variable it breaks to fail the plan.

mock_provider "google" {}

# notification_channels is deliberately omitted: it is deprecated and defaults
# to [], so every run here also proves callers may leave it out.
variables {
  project_id   = "fixture-project"
  name         = "fixture-sa"
  wif-pool     = "projects/123/locations/global/workloadIdentityPools/fixture"
  repository   = "chainguard-dev/fixture"
  refspec      = "refs/heads/main"
  workflow_ref = ".github/workflows/x.yaml"
}

run "pinned_branch_and_workflow" {
  command = plan

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }

  assert {
    condition     = length(terraform_data.wildcard_policy) == 0
    error_message = "a pinned identity needs no wildcard policy resource"
  }
}

run "pull_request_and_workflow" {
  command = plan

  variables {
    refspec = "pull_request"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }
}

run "pull_request_target_and_workflow" {
  command = plan

  variables {
    refspec = "pull_request_target"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }
}

run "version_tags_and_workflow" {
  command = plan

  variables {
    refspec = "version_tags"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }
}

run "pinned_tag_and_workflow" {
  command = plan

  variables {
    refspec = "refs/tags/v1"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }
}

run "justified_any_ref" {
  command = plan

  variables {
    refspec                = "*"
    wildcard_justification = "#0: fixture"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }

  # The binding depends on this resource, which is what keeps the justification
  # on a targeted plan's path and fails one unknown at plan; see main.tf.
  assert {
    condition     = length(terraform_data.wildcard_policy) == 1
    error_message = "a wildcard identity must plan its wildcard policy resource"
  }
}

run "justified_any_workflow" {
  command = plan

  variables {
    workflow_ref           = "*"
    wildcard_justification = "#0: fixture"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }
}

run "justified_any_ref_any_workflow" {
  command = plan

  variables {
    refspec                = "*"
    workflow_ref           = "*"
    wildcard_justification = "#0: fixture"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }
}

run "justified_pull_request_any_workflow" {
  command = plan

  variables {
    refspec                = "pull_request"
    workflow_ref           = "*"
    wildcard_justification = "#0: fixture"
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "expected no wildcard policy violations"
  }
}

run "notification_channels_still_accepted" {
  command = plan

  variables {
    notification_channels = ["projects/fixture-project/notificationChannels/1"]
  }

  assert {
    condition     = length(output.wildcard_policy_violations) == 0
    error_message = "passing the deprecated notification_channels must keep working"
  }
}

run "unjustified_any_ref" {
  command = plan

  variables {
    refspec = "*"
  }

  expect_failures = [var.wildcard_justification]
}

run "unjustified_any_workflow" {
  command = plan

  variables {
    workflow_ref = "*"
  }

  expect_failures = [var.wildcard_justification]
}

# A plan targeting only the binding must still fail. This run fails if the
# binding's depends_on on terraform_data.wildcard_policy is removed.
run "targeted_binding_unjustified_any_ref" {
  command = plan

  plan_options {
    target = [google_service_account_iam_binding.allow-impersonation]
  }

  variables {
    refspec = "*"
  }

  expect_failures = [var.wildcard_justification]
}

run "whitespace_justification_is_unjustified" {
  command = plan

  variables {
    refspec                = "*"
    wildcard_justification = " \t "
  }

  expect_failures = [var.wildcard_justification]
}

run "glob_refspec" {
  command = plan

  variables {
    refspec = "refs/heads/*"
  }

  expect_failures = [var.refspec]
}

run "ref_pinned_workflow_ref" {
  command = plan

  variables {
    workflow_ref = ".github/workflows/x.yaml@refs/heads/main"
  }

  expect_failures = [var.workflow_ref]
}

run "ref_pinned_additional_workflow_ref" {
  command = plan

  variables {
    additional_federations = [{
      refspec      = "refs/heads/main"
      workflow_ref = ".github/workflows/x.yaml@refs/heads/main"
    }]
  }

  expect_failures = [var.additional_federations]
}

run "plain_additional_workflow_ref_is_compliant" {
  command = plan

  variables {
    additional_federations = [{
      refspec      = "refs/heads/main"
      workflow_ref = ".github/workflows/x.yaml"
    }]
  }

  assert {
    condition     = !contains(output.wildcard_policy_violations, "ref-pinned-additional-workflow_ref")
    error_message = "a plain additional_federations workflow_ref must not be flagged"
  }
}

run "glob_workflow_ref" {
  command = plan

  variables {
    workflow_ref = ".github/workflows/*.yaml"
  }

  expect_failures = [var.workflow_ref]
}

run "stale_justification" {
  command = plan

  variables {
    wildcard_justification = "#0: fixture"
  }

  expect_failures = [var.wildcard_justification]
}

run "members_unchanged_for_justified_any_ref" {
  command = plan

  variables {
    refspec                = "*"
    wildcard_justification = "#0: fixture"
  }

  assert {
    condition     = google_service_account_iam_binding.allow-impersonation.members == toset(["principalSet://iam.googleapis.com/projects/123/locations/global/workloadIdentityPools/fixture/attribute.exactanyref/chainguard-dev/fixture|chainguard-dev/fixture/.github/workflows/x.yaml"])
    error_message = "setting wildcard_justification changed the member string"
  }
}
