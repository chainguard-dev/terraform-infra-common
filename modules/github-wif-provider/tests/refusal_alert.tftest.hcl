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
      "protoPayload.methodName=(\"google.identity.sts.v1.SecurityTokenService.ExchangeToken\" OR \"google.identity.sts.v1beta.SecurityTokenService.ExchangeToken\")",
      "protoPayload.resourceName=\"projects/123456/locations/global/workloadIdentityPools/fixture-pool/providers/github-provider\"",
      "protoPayload.status.message:\"attribute condition\"",
      "protoPayload.authenticationInfo.principalSubject=~\"^repo:example-org(@[0-9]+)?/\"",
    ])
    error_message = "the filter must select v1 and v1beta ExchangeToken refusals at this provider's attribute condition for github_org repositories"
  }
  assert {
    condition     = google_monitoring_alert_policy.refused_exchange[0].conditions[0].condition_matched_log[0].label_extractors["repository"] == "REGEXP_EXTRACT(protoPayload.authenticationInfo.principalSubject, \"^repo:[^/:]+/([^/:@]+)\")"
    error_message = "the repository label must be the repository name from the subject claim, without an immutable subject's @<id>"
  }
  assert {
    condition     = google_monitoring_alert_policy.refused_exchange[0].notification_channels == tolist(["projects/fixture-project/notificationChannels/1"])
    error_message = "the alert must route to refusal_alert.notification_channels"
  }
}

# The filter's subject pattern and the label extractor, run against the subject
# forms GitHub sends. Logging's regular expressions are RE2, as Terraform's are.
run "subject_pattern_matches_default_and_immutable_subjects" {
  command = apply
  assert {
    condition = alltrue([for sub in [
      "repo:example-org/repo-c:ref:refs/heads/main",
      "repo:example-org@123456789/repo-c@987654:ref:refs/heads/main",
    ] : can(regex(regex("principalSubject=~\"([^\"]+)\"$", google_monitoring_alert_policy.refused_exchange[0].conditions[0].condition_matched_log[0].filter)[0], sub))])
    error_message = "the subject clause must match github_org's default and immutable subjects"
  }
  assert {
    condition = !anytrue([for sub in [
      "repo:a-fork-owner/repo-c:ref:refs/heads/main",
      "repo:example-org-fork/repo-c:ref:refs/heads/main",
      "repo:example-orgx@1/repo-c@2:ref:refs/heads/main",
    ] : can(regex(regex("principalSubject=~\"([^\"]+)\"$", google_monitoring_alert_policy.refused_exchange[0].conditions[0].condition_matched_log[0].filter)[0], sub))])
    error_message = "the subject clause must leave out forks and other organizations"
  }
  assert {
    condition = alltrue([for sub in [
      "repo:example-org/repo-c:ref:refs/heads/main",
      "repo:example-org@123456789/repo-c@987654:ref:refs/heads/main",
    ] : regex(regex(", \"(.+)\"\\)$", google_monitoring_alert_policy.refused_exchange[0].conditions[0].condition_matched_log[0].label_extractors["repository"])[0], sub)[0] == "repo-c"])
    error_message = "the repository label must be the bare repository name for both subject forms"
  }
}

run "documentation_fits_slack_with_a_long_owner_and_root" {
  command = apply
  variables {
    project_id = "fixture-project-29-characters"
    name       = "fixture-pool-id-of-32-characters"
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = join("", [for i in range(64) : "o"])
      terraform_root        = join("", [for i in range(128) : "r"])
    }
  }
  # Monitoring fills in the label when it sends the notification: up to 100
  # characters for a repository name at each use.
  assert {
    condition     = length(google_monitoring_alert_policy.refused_exchange[0].documentation[0].subject) + length(google_monitoring_alert_policy.refused_exchange[0].documentation[0].content) + (100 - length("$${log.extracted_label.repository}")) * length(split("$${log.extracted_label.repository}", google_monitoring_alert_policy.refused_exchange[0].documentation[0].content)) <= 2700
    error_message = "the rendered notification must stay under Slack's 3000-character limit, with room for the policy name"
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
      "example-org/$${log.extracted_label.repository}",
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

# The published module never limited these lengths, so a refusal-only caller
# with a long root keeps planning as long as its notification fits.
run "refusal_only_with_a_long_root_still_plans" {
  command = plan
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = join("", [for i in range(64) : "o"])
      terraform_root        = join("", [for i in range(200) : "r"])
    }
  }
  assert {
    condition     = length(google_monitoring_alert_policy.refused_exchange) == 1 && local.refusal_worst <= local.slack_budget
    error_message = "a refusal alert whose notification fits Slack must plan, whatever the owner and root lengths (worst ${local.refusal_worst} of ${local.slack_budget})"
  }
}

# Only a notification that can't fit is refused, at the alert itself.
run "refusal_documentation_too_long_for_slack_rejected" {
  command = plan
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "the fixture team"
      terraform_root        = join("", [for i in range(600) : "r"])
    }
  }
  expect_failures = [google_monitoring_alert_policy.refused_exchange]
}

# The runs above plan against the state earlier applies left, where the
# provider's name is known. These start from an empty state, as a new pool
# does, where the mock leaves the name unknown until apply. The budget must
# still be decided at plan, before the pool and provider are created.
run "refusal_budget_rejected_before_a_new_pool_exists" {
  command   = plan
  state_key = "new_pool_too_long"
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "the fixture team"
      terraform_root        = join("", [for i in range(600) : "r"])
    }
  }
  expect_failures = [google_monitoring_alert_policy.refused_exchange]
}

run "refusal_budget_known_at_plan_for_a_new_pool" {
  command   = plan
  state_key = "new_pool_fits"
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = join("", [for i in range(64) : "o"])
      terraform_root        = join("", [for i in range(200) : "r"])
    }
  }
  assert {
    condition     = local.refusal_worst <= local.slack_budget
    error_message = "a new pool's refusal budget must be known at plan and fit (worst ${local.refusal_worst} of ${local.slack_budget})"
  }
}

# length() counts grapheme clusters, so "r" followed by 6,000 combining acute
# accents (U+0301) is one character to it, though it is 6,001 code points and
# 12,001 bytes of UTF-8. Counting code points refuses it at plan, from an
# empty state, before Monitoring would refuse the content at apply.
run "refusal_budget_counts_code_points_before_a_new_pool_exists" {
  command   = plan
  state_key = "new_pool_decomposed"
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "the fixture team"
      terraform_root        = "r${join("", [for i in range(6) : join("", [for j in range(1000) : "\u0301"])])}"
    }
  }
  expect_failures = [google_monitoring_alert_policy.refused_exchange]
}

# Each precomposed é (U+00E9) is one code point and two bytes. The rest of the
# content is ASCII.
run "refusal_counts_bytes_as_utf8" {
  command   = plan
  state_key = "new_pool_multibyte"
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "the fixture team"
      terraform_root        = join("", [for i in range(100) : "\u00e9"])
    }
  }
  assert {
    condition     = local.refusal_content_bytes == length(regexall("(?s).", local.refusal_content_bound)) + 100
    error_message = "the byte count must be the content's UTF-8 length (${local.refusal_content_bytes} bytes)"
  }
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
