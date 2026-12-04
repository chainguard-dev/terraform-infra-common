# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {
  override_resource {
    target = google_iam_workload_identity_pool_provider.this
    values = {
      name = "projects/123456/locations/global/workloadIdentityPools/fixture-pool/providers/github-provider"
    }
  }
}

variables {
  project_id           = "fixture-project"
  name                 = "fixture-pool"
  github_org           = "example-org"
  github_org_id        = "123456789"
  allowed_repositories = ["example-org/repo-b", "example-org/repo-a"]
  refusal_alert = {
    notification_channels = ["projects/fixture-project/notificationChannels/1"]
    owner                 = "the fixture team"
    terraform_root        = "fixture/root"
  }
}

run "no_alert_by_default" {
  command = plan
  variables {
    github_org_id        = ""
    allowed_repositories = []
    refusal_alert        = null
  }
  assert {
    condition     = length(google_monitoring_alert_policy.refused_exchange) == 0
    error_message = "a pool with the org-only condition must not create a refusal alert unless asked"
  }
}

# The expected filter uses the fields and values of an attribute-condition
# refusal as STS writes it to the Data Access audit log.
run "filter_selects_attribute_condition_refusals_for_this_provider" {
  command = apply
  assert {
    condition = google_monitoring_alert_policy.refused_exchange[0].conditions[0].condition_matched_log[0].filter == join("\n", [
      "log_id(\"cloudaudit.googleapis.com/data_access\")",
      "protoPayload.serviceName=\"sts.googleapis.com\"",
      "protoPayload.methodName=\"google.identity.sts.v1.SecurityTokenService.ExchangeToken\"",
      "protoPayload.resourceName=\"projects/123456/locations/global/workloadIdentityPools/fixture-pool/providers/github-provider\"",
      "protoPayload.status.message:\"attribute condition\"",
      "protoPayload.authenticationInfo.principalSubject=~\"^repo:example-org/\"",
    ])
    error_message = "the filter must select ExchangeToken refusals at this provider's attribute condition for github_org repositories"
  }
  assert {
    condition     = google_monitoring_alert_policy.refused_exchange[0].conditions[0].condition_matched_log[0].label_extractors["repository"] == "REGEXP_EXTRACT(protoPayload.authenticationInfo.principalSubject, \"^repo:([^:]+):\")"
    error_message = "the repository label must come from the subject claim's repo:<owner>/<repo> prefix"
  }
  assert {
    condition     = google_monitoring_alert_policy.refused_exchange[0].notification_channels == tolist(["projects/fixture-project/notificationChannels/1"])
    error_message = "the alert must route to refusal_alert.notification_channels"
  }
}

run "documentation_carries_description_and_troubleshooting" {
  command = apply
  assert {
    condition     = length(trimspace(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content)) > 0 && google_monitoring_alert_policy.refused_exchange[0].documentation[0].mime_type == "text/markdown"
    error_message = "the alert must carry markdown documentation"
  }
  assert {
    condition = alltrue([for want in [
      "**What fired:**",
      "**Troubleshooting:**",
      "security incident",
      "$${log.extracted_label.repository}",
      "fixture/root",
      "the fixture team",
      "https://console.cloud.google.com/logs/query;query=",
      "?project=fixture-project",
      "If they match, the organization-ID clause refused it",
    ] : strcontains(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content, want)])
    error_message = "the documentation must say what fired, name the fix location and owner, explain an org-ID refusal, and link the Logs Explorer query"
  }
  # Logs Explorer reads a literal "+" in ;query=, so a "+" for a space would
  # search for "attribute+condition" and match nothing.
  assert {
    condition     = strcontains(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content, "protoPayload.status.message%3A%22attribute%20condition%22") && !strcontains(local.refusal_logs_url, "+")
    error_message = "the Logs Explorer link must percent-encode spaces as %20"
  }
  # A branch name in the subject could close a code span and inject markdown.
  assert {
    condition     = !strcontains(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content, "log.extracted_label.subject")
    error_message = "the documentation must not render the free-form subject label"
  }
}

# The branch a pool with an allowlist and no github_org_id gets, as dev-eco does.
run "documentation_without_org_id" {
  command = apply
  variables {
    github_org_id = ""
  }
  assert {
    condition     = strcontains(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content, "5. If the repository is already listed, compare the applied `attributeCondition` (`gcloud iam workload-identity-pools providers describe github-provider --workload-identity-pool=fixture-pool --location=global --project=fixture-project`) with Terraform, and escalate to the fixture team.")
    error_message = "without github_org_id, step 5 must give the providers describe command for this pool and name the owner"
  }
  assert {
    condition     = !strcontains(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content, "security incident")
    error_message = "without github_org_id, the documentation must not describe an org-ID refusal"
  }
}

# Slack replaces documentation longer than 3000 characters with a notice, so
# the page would arrive with no troubleshooting steps. The margin covers the
# label values filled in at notification time.
run "documentation_fits_slack_for_a_large_pool" {
  command = apply
  variables {
    project_id           = "fixture-project-long-id"
    name                 = "fixture-project-long-id-pool-x"
    allowed_repositories = [for i in range(30) : "example-org/a-long-repository-name-${i}"]
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "the fixture team"
      terraform_root        = "example-org/monorepo env/fixture-project-long-id/iac/050-bootstrap-wif"
    }
  }
  assert {
    condition     = length(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content) < 2500
    error_message = "the rendered documentation must stay well under Slack's 3000-character limit"
  }
}

# Callers outside mono may narrow the condition without an alert.
run "allowlist_without_alert_creates_none" {
  command = plan
  variables {
    refusal_alert = null
  }
  assert {
    condition     = length(google_monitoring_alert_policy.refused_exchange) == 0
    error_message = "allowed_repositories and github_org_id without refusal_alert must plan and create no alert"
  }
}

run "alert_without_channels_rejected" {
  command = plan
  variables {
    refusal_alert = {
      notification_channels = []
      owner                 = "the fixture team"
      terraform_root        = "fixture/root"
    }
  }
  expect_failures = [var.refusal_alert]
}

run "alert_with_blank_owner_rejected" {
  command = plan
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = " "
      terraform_root        = "fixture/root"
    }
  }
  expect_failures = [var.refusal_alert]
}

run "alert_with_blank_terraform_root_rejected" {
  command = plan
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "the fixture team"
      terraform_root        = ""
    }
  }
  expect_failures = [var.refusal_alert]
}
