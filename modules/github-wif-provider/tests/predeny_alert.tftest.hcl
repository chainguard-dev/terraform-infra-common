# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {
  override_resource {
    target = google_iam_workload_identity_pool.this
    values = {
      name = "projects/123456/locations/global/workloadIdentityPools/fixture-pool"
    }
  }
  override_resource {
    target = google_iam_workload_identity_pool_provider.this
    values = {
      name = "projects/123456/locations/global/workloadIdentityPools/fixture-pool/providers/github-provider"
    }
  }
}

variables {
  project_id            = "fixture-project"
  name                  = "fixture-pool"
  github_org            = "example-org"
  proposed_repositories = ["example-org/repo-b", "example-org/repo.a", "example-org/repo-b"]
  refusal_alert = {
    notification_channels = ["projects/fixture-project/notificationChannels/1"]
    owner                 = "the fixture team"
    terraform_root        = "fixture/root"
  }
}

run "no_alert_by_default" {
  command = plan
  variables {
    proposed_repositories = []
    refusal_alert         = null
  }
  assert {
    condition     = length(google_monitoring_alert_policy.unlisted_exchange) == 0
    error_message = "a pool without proposed_repositories must not create a pre-deny alert"
  }
}

# The pre-deny alert comes before the allowlist, so the condition stays
# org-only while it runs.
run "proposed_list_leaves_the_condition_alone" {
  command = plan
  assert {
    condition     = google_iam_workload_identity_pool_provider.this.attribute_condition == "assertion.repository_owner == 'example-org'"
    error_message = "proposed_repositories must not change the attribute condition"
  }
}

# Every ExchangeToken audit entry has a status object, empty when STS accepted
# the token, so the filter selects acceptances by the absence of a status code.
# The repository comes from the mapped principal, whose subject main.tf builds
# from workflow_ref.
run "filter_selects_accepted_exchanges_from_unlisted_repositories" {
  command = apply
  assert {
    condition = google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].filter == join("\n", [
      "log_id(\"cloudaudit.googleapis.com/data_access\")",
      "protoPayload.serviceName=\"sts.googleapis.com\"",
      "protoPayload.methodName=(\"google.identity.sts.v1.SecurityTokenService.ExchangeToken\" OR \"google.identity.sts.v1beta.SecurityTokenService.ExchangeToken\")",
      "protoPayload.resourceName=\"projects/123456/locations/global/workloadIdentityPools/fixture-pool/providers/github-provider\"",
      "NOT protoPayload.status.code:*",
      "NOT protoPayload.metadata.mapped_principal=~\"^principal://[^/]+/projects/[^/]+/locations/[^/]+/workloadIdentityPools/[^/]+/subject/(example-org/repo-b|example-org/repo[.]a)/\"",
    ])
    error_message = "the filter must select v1 and v1beta exchanges accepted at this provider whose mapped principal names no proposed repository, with each name matched literally and in full"
  }
  assert {
    condition     = google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].label_extractors["repository"] == "REGEXP_EXTRACT(protoPayload.metadata.mapped_principal, \"^principal://[^/]+/projects/[^/]+/locations/[^/]+/workloadIdentityPools/[^/]+/subject/([^/]+/[^/]+)/\")"
    error_message = "the repository label must be the <owner>/<repo> prefix of the mapped principal's subject"
  }
  assert {
    condition     = google_monitoring_alert_policy.unlisted_exchange[0].notification_channels == tolist(["projects/fixture-project/notificationChannels/1"]) && google_monitoring_alert_policy.unlisted_exchange[0].severity == "WARNING"
    error_message = "the alert must route to refusal_alert.notification_channels as a warning: nothing has failed yet"
  }
}

run "documentation_carries_description_and_troubleshooting" {
  command = apply
  assert {
    condition     = google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].mime_type == "text/markdown"
    error_message = "the alert must carry markdown documentation"
  }
  assert {
    condition = alltrue([for want in [
      "**What fired:**",
      "**Troubleshooting:**",
      "$${log.extracted_label.repository}",
      "`fixture/root`",
      "the fixture team",
      "`principalSet://…/workloadIdentityPools/fixture-pool/*`",
      "`principal://…/subject/<owner>/<repo>/…`",
      "Add it to `refused_repositories` there",
      "all six checks",
      "https://console.cloud.google.com/logs/query;query=",
      ";duration=P1D?project=fixture-project",
    ] : strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, want)])
    error_message = "the documentation must say what fired, name the fix location and owner, list every kind of grant a repository can rely on, say how to record a refusal, state the 24-hour rule, and link a 24-hour Logs Explorer query"
  }
  # Logs Explorer reads a literal "+" in ;query= as a "+", not a space.
  assert {
    condition     = strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "NOT%20protoPayload.status.code%3A%2A") && !strcontains(local.predeny_logs_url, "+")
    error_message = "the Logs Explorer link must percent-encode spaces as %20"
  }
}

# A repository the operator decided to refuse must stop matching without
# joining the allowlist, or the 24 hours with no matches never come.
run "refused_repositories_stop_matching_without_joining_the_allowlist" {
  command = apply
  variables {
    refused_repositories = ["example-org/old.tool"]
  }
  assert {
    condition     = endswith(google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].filter, "/subject/(example-org/old[.]tool|example-org/repo-b|example-org/repo[.]a)/\"")
    error_message = "refused repositories must join the filter's exclusion, escaped and anchored like proposed ones"
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.this.attribute_condition == "assertion.repository_owner == 'example-org'"
    error_message = "refused repositories must not change the attribute condition"
  }
}

run "repository_both_refused_and_proposed_rejected" {
  command = plan
  variables {
    refused_repositories = ["example-org/repo-b"]
  }
  expect_failures = [var.refused_repositories]
}

run "repository_both_refused_and_allowed_rejected" {
  command = plan
  variables {
    allowed_repositories = ["example-org/repo-c"]
    refused_repositories = ["example-org/repo-c"]
  }
  expect_failures = [var.refused_repositories]
}

# The filter's exclusion and the label extractor, run against mapped principals
# as STS logs them. Logging's regular expressions are RE2, as Terraform's are.
# The mapped principal is built from workflow_ref, so a listed repository is
# excluded whatever form its subject claim takes: default, immutable
# (repo:example-org@1/repo-b@2:...) or customized.
run "exclusion_matches_listed_repositories_by_mapped_principal" {
  command = apply
  variables {
    refused_repositories = ["example-org/old.tool"]
  }
  assert {
    condition = alltrue([for p in [
      "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/repo-b/.github/workflows/ci.yaml|refs/heads/main",
      "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/repo.a/.github/workflows/release.yaml|refs/tags/v1.0.0",
      "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/old.tool/.github/workflows/ci.yaml|refs/pull/1/merge",
    ] : can(regex(regex("mapped_principal=~\"([^\"]+)\"$", google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].filter)[0], p))])
    error_message = "a proposed or refused repository's exchanges must match the exclusion, so they don't fire"
  }
  assert {
    condition = !anytrue([for p in [
      "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/repo-c/.github/workflows/ci.yaml|refs/heads/main",
      "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/repo-bx/.github/workflows/ci.yaml|refs/heads/main",
      "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/repoxa/.github/workflows/ci.yaml|refs/heads/main",
      "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/repo-c/.github/workflows/ci.yaml|refs/heads/x/subject/example-org/repo-b/y",
      "",
    ] : can(regex(regex("mapped_principal=~\"([^\"]+)\"$", google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].filter)[0], p))])
    error_message = "an unlisted repository, a name that only starts with a listed one, an unescaped dot, a listed name in a branch, or no mapped principal must not match the exclusion"
  }
  assert {
    condition     = regex(regex(", \"(.+)\"\\)$", google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].label_extractors["repository"])[0], "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/fixture-pool/subject/example-org/repo-c/.github/workflows/ci.yaml|refs/heads/main")[0] == "example-org/repo-c"
    error_message = "the label extractor must yield <owner>/<repo>"
  }
}

# Both patterns walk the principal's fixed path, so a pool, owner or repository
# named "subject" cannot shift where the repository is read from.
run "exclusion_and_label_hold_with_a_pool_named_subject" {
  command = apply
  variables {
    name                  = "subject"
    github_org            = "subject"
    proposed_repositories = ["subject/subject"]
  }
  assert {
    condition     = can(regex(regex("mapped_principal=~\"([^\"]+)\"$", google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].filter)[0], "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/subject/subject/subject/subject/.github/workflows/ci.yaml|refs/heads/main"))
    error_message = "the listed repository must match the exclusion when the pool is named subject"
  }
  assert {
    condition     = !can(regex(regex("mapped_principal=~\"([^\"]+)\"$", google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].filter)[0], "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/subject/subject/subject/unlisted/.github/workflows/ci.yaml|refs/heads/main"))
    error_message = "an unlisted repository must not match the exclusion through the pool ID"
  }
  assert {
    condition     = regex(regex(", \"(.+)\"\\)$", google_monitoring_alert_policy.unlisted_exchange[0].conditions[0].condition_matched_log[0].label_extractors["repository"])[0], "principal://iam.googleapis.com/projects/123456/locations/global/workloadIdentityPools/subject/subject/subject/unlisted/.github/workflows/ci.yaml|refs/heads/main")[0] == "subject/unlisted"
    error_message = "the label must name the repository, not the pool"
  }
}

# Slack replaces a notification longer than 3000 characters with a notice. The
# rendered length below assumes the longest label Monitoring can fill in (a
# 39-character owner and a 100-character repository) at each use, and leaves
# 300 characters for the policy name and the rest of the message. The case:
# 14 long names, a 32-character pool ID and a 29-character project ID, with a
# 64-character owner and a 128-character terraform_root.
run "documentation_fits_slack_with_the_longest_fields" {
  command = apply
  variables {
    project_id            = "fixture-project-29-characters"
    name                  = "fixture-pool-id-of-32-characters"
    proposed_repositories = [for i in range(14) : format("example-org/a-long-repository-name-%02d", i)]
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = join("", [for i in range(64) : "o"])
      terraform_root        = join("", [for i in range(128) : "r"])
    }
  }
  assert {
    condition     = length(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].subject) + length(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content) + (140 - length("$${log.extracted_label.repository}")) * length(split("$${log.extracted_label.repository}", google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content)) <= 2700
    error_message = "the rendered notification must stay under Slack's limit"
  }
}

# The cutoff: the largest list whose full-filter rendering still fits takes the
# full link, and one more repository takes the short one. Both stay in budget.
# With a 110-character terraform_root and these IDs, that is 1 of these names.
run "documentation_just_under_the_cutoff_links_the_full_filter" {
  command = apply
  variables {
    project_id            = "fixture-project-29-characters"
    name                  = "fixture-pool-id-of-32-characters"
    proposed_repositories = [for i in range(1) : format("example-org/a-long-repository-name-%02d", i)]
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "Infrastructure Engineering"
      terraform_root        = join("", [for i in range(110) : "r"])
    }
  }
  assert {
    condition = alltrue([
      local.predeny_link_is_full,
      local.predeny_full_worst > local.predeny_slack_budget - 60,
      strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "mapped_principal%3D~"),
      strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "not only the query above showing no matches"),
      !strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "condition holds the full filter"),
    ])
    error_message = "just under the cutoff, the link must carry the full filter and the rendering must be near the budget (worst ${local.predeny_full_worst} of ${local.predeny_slack_budget})"
  }
  assert {
    condition     = length(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].subject) + length(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content) + (140 - length("$${log.extracted_label.repository}")) * length(split("$${log.extracted_label.repository}", google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content)) <= 2700
    error_message = "the rendered notification must stay under Slack's limit"
  }
}

run "documentation_just_over_the_cutoff_links_accepted_exchanges" {
  command = apply
  variables {
    project_id            = "fixture-project-29-characters"
    name                  = "fixture-pool-id-of-32-characters"
    proposed_repositories = [for i in range(2) : format("example-org/a-long-repository-name-%02d", i)]
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "Infrastructure Engineering"
      terraform_root        = join("", [for i in range(110) : "r"])
    }
  }
  assert {
    condition = alltrue([
      !local.predeny_link_is_full,
      !strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "mapped_principal%3D~"),
      strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "NOT%20protoPayload.status.code%3A%2A"),
      strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "the alert policy's condition holds the full filter"),
      strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "not only the alert policy's condition filter showing no matches"),
    ])
    error_message = "one past the cutoff, the link must show the provider's accepted exchanges, and the text must point to the condition filter for the 24-hour check"
  }
  assert {
    condition     = length(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].subject) + length(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content) + (140 - length("$${log.extracted_label.repository}")) * length(split("$${log.extracted_label.repository}", google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content)) <= 2700
    error_message = "the rendered notification must stay under Slack's limit"
  }
}

# When even the short link overflows, plan fails rather than ship an alert
# Slack would replace with a notice. The root is long enough to overflow the
# pre-deny alert and short enough for the refusal alert to fit, so only the
# pre-deny precondition fails.
run "documentation_over_budget_even_with_the_short_link_rejected" {
  command = plan
  variables {
    project_id            = "fixture-project-29-characters"
    name                  = "fixture-pool-id-of-32-characters"
    proposed_repositories = [for i in range(2) : format("example-org/a-long-repository-name-%02d", i)]
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "Infrastructure Engineering"
      terraform_root        = join("", [for i in range(300) : "r"])
    }
  }
  expect_failures = [google_monitoring_alert_policy.unlisted_exchange]
}

# The runs above plan against the state earlier applies left, where the pool's
# and provider's names are known. These start from an empty state, as a new
# pool does, where the mock leaves both names unknown until apply. The budget
# and the link choice must still be decided at plan, before the pool and
# provider are created.
run "documentation_over_budget_rejected_before_a_new_pool_exists" {
  command   = plan
  state_key = "new_pool_too_long"
  variables {
    project_id            = "fixture-project-29-characters"
    name                  = "fixture-pool-id-of-32-characters"
    proposed_repositories = [for i in range(2) : format("example-org/a-long-repository-name-%02d", i)]
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "Infrastructure Engineering"
      terraform_root        = join("", [for i in range(300) : "r"])
    }
  }
  expect_failures = [google_monitoring_alert_policy.unlisted_exchange]
}

# length() counts grapheme clusters, so "r" followed by 6,000 combining acute
# accents (U+0301) is one character to it, though it is 6,001 code points and
# 12,001 bytes of UTF-8. Counting code points refuses it at plan, from an
# empty state, before Monitoring would refuse the content at apply.
run "documentation_with_combining_marks_rejected_before_a_new_pool_exists" {
  command   = plan
  state_key = "new_pool_decomposed"
  variables {
    refusal_alert = {
      notification_channels = ["projects/fixture-project/notificationChannels/1"]
      owner                 = "the fixture team"
      terraform_root        = "r${join("", [for i in range(6) : join("", [for j in range(1000) : "\u0301"])])}"
    }
  }
  expect_failures = [google_monitoring_alert_policy.unlisted_exchange, google_monitoring_alert_policy.refused_exchange]
}

# Each precomposed é (U+00E9) is one code point and two bytes, and each … in
# the template is one code point and three, so the byte count is the code
# point count plus those extra bytes.
run "documentation_counts_bytes_as_utf8" {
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
    condition     = local.predeny_full_bytes == length(regexall("(?s).", local.predeny_doc_full_bound)) + 100 + 2 * length(regexall("…", local.predeny_doc_full_bound))
    error_message = "the byte count must be the content's UTF-8 length (${local.predeny_full_bytes} bytes)"
  }
}

run "link_choice_known_at_plan_for_a_new_pool" {
  command   = plan
  state_key = "new_pool_typical"
  variables {
    proposed_repositories = [for i in range(5) : "example-org/a-long-repository-name-${i}"]
  }
  assert {
    condition     = local.predeny_link_is_full && local.predeny_full_worst <= local.predeny_slack_budget
    error_message = "a new pool's link choice and budget must be known at plan, and a 5-repository pool takes the full link (worst ${local.predeny_full_worst} of ${local.predeny_slack_budget})"
  }
}

# A typical pool's link carries the full filter, so it gives check 1's
# result directly; checks 2 to 5 still apply.
run "documentation_links_the_full_filter_for_a_typical_pool" {
  command = apply
  variables {
    proposed_repositories = [for i in range(5) : "example-org/a-long-repository-name-${i}"]
  }
  assert {
    condition = alltrue([
      strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "mapped_principal%3D~"),
      strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "not only the query above showing no matches"),
      !strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "condition holds the full filter"),
    ])
    error_message = "a 5-repository pool's link must carry the full filter"
  }
}

# An empty 24 hours is not enough: the cutover needs the README's whole
# checklist, including the checks a sink, an exclusion or a log view filter
# could otherwise defeat. The notification links it, and the README holds it.
run "documentation_requires_the_cutover_checklist" {
  command = apply
  assert {
    condition     = strcontains(google_monitoring_alert_policy.unlisted_exchange[0].documentation[0].content, "until all six checks in the [cutover checklist](https://github.com/chainguard-dev/terraform-infra-common/blob/main/modules/github-wif-provider/README.md#cutover-checklist) hold, not only")
    error_message = "the cutover step must require every check in the README's cutover checklist, and link it"
  }
  assert {
    condition = alltrue([for want in [
      "## Cutover checklist",
      "only when all six\nhold: checks 1 to 5 for the last 24 hours, and check 6 however quiet the alert\nhas been.",
      "1. The alert's query shows no matches.",
      "shows the pool's known workflows\n   exchanging tokens throughout those 24 hours",
      "no exclusion on the `_Default` sink, and no other\n   sink that routes",
      "through a\n   [log view](https://cloud.google.com/logging/docs/logs-views) whose filter\n   keeps every `sts.googleapis.com` entry",
      "5. The STS `ADMIN_READ` Data Access audit configuration covered the whole",
      "principal's exchanges are never logged",
      "Restart the 24 hours after",
      # Check 5 covers inherited coverage, not only the project's own policy:
      # every ancestor, both service keys, their change history, and moves.
      "`gcloud projects get-ancestors <project>`",
      "`auditConfigs` for both `sts.googleapis.com` and `allServices`",
      "At the project and every ancestor, an Admin\n     Activity query for `SetIamPolicy`",
      "`MoveProject` and `MoveFolder`",
      # Move history comes from each source's own log: an organization-scope
      # query misses a folder's own move, and a v1 projects.update can change
      # a project's parent without either move method.
      "Admin Activity log of the\n     project and of each ancestor folder",
      "organization-scope query doesn't search",
      "confirmed covers every one of them for the whole window",
      "`UpdateProject` calls that\n     change the project's parent",
      "[v1 `projects.update` migration]",
      # Entries may carry a versioned method name, which a search on the
      # short names misses; an update whose parent change is unclear is a gap.
      "`cloudresourcemanager.v3.projects.move`",
      "`cloudresourcemanager.v3.folders.move`",
      "`cloudresourcemanager.v1.projects.update`",
      "protoPayload.methodName=~\"(?i)(MoveProject|MoveFolder|UpdateProject|projects\\.move|folders\\.move|projects\\.update)$\"",
      "effect on the parent you can't tell from its request and response is a\n     gap",
      "any of this evidence unavailable",
      # Check 6 is unconditional: a workflow that runs less often than the
      # window, such as a weekly release, leaves the alert nothing to match,
      # and a grant in another root escapes a per-directory lint. The
      # inventory reads every binding that names the pool, of each kind.
      "6. The proposed list is reconciled with every grant that names the pool, even\n   if the alert never fired.",
      "such as a weekly release",
      "misses grants made in other roots",
      "gcloud asset search-all-iam-policies --scope=organizations/<org-id>",
      "--query='policy:\"workloadIdentityPools/<pool-id>/\"'",
      "**A direct subject or attribute grant**",
      "**A service account binding** (`roles/iam.workloadIdentityUser`",
      "**A whole-pool grant**",
      "list the workflows that use it",
      "A repository the inventory adds restarts the 24 hours.",
      # The search reads one scope, so every scope with grants is searched;
      # a whole-pool grant's callers are resolved through reusable workflow
      # inputs and variables; anything unresolved holds the cutover.
      "in every scope where\n   the pool has grants",
      "Run it once for each such scope",
      "inputs.workload_identity_provider",
      "Follow each such\n     workflow to every caller, and resolve the value the caller passes",
      "Don't cut over while any of this is unresolved: a scope you can't search,\n   no authoritative scope inventory and no enforced bound, a binding you\n   can't map to repositories, or a caller or provider value you can't\n   resolve.",
      # Neither known-scope searches nor the exchange log prove the scope
      # list complete: an exchange names no granting scope, and a workflow
      # can go a whole retention without one. Only an authoritative scope
      # inventory or an enforced bound does, and the cutover holds without
      # either, however clean the searches and look-back are.
      "Searching every scope you know of doesn't prove the list of scopes is\n   complete.",
      "The pool's STS log doesn't prove it either.",
      "not the scope that\n   grants access, so a known binding can hide a grant in another scope.",
      "authenticating only for a release, leaving no exchange at all.",
      "**An authoritative inventory of granting scopes**",
      # A bound counts only if it controls the SetIamPolicy write in every
      # scope, external organizations and standalone projects included, and
      # bindings that predate it are searched. A control confined to the
      # pool's own organization, or a deny on the principals' access, holds.
      # Either evidence covers existing grants as well as future writes, so
      # the inventory route too must account for a binding that predates
      # it, in an omitted external or standalone scope.
      "Either kind below qualifies only if it covers both the\n   grants that already exist and the ones that could be written later, in\n   every organization and in projects outside any organization.",
      "The inventory also\n     has to account for bindings written before it, or before the\n     restriction it relies on, took effect: a scope it omits, external or\n     standalone included, needs a search that shows no binding naming the\n     pool remains there.",
      "An inventory of where grants can be written today\n     doesn't show that an older grant is gone.",
      "**An enforced bound on where grants can be written**",
      "the evidence is a control on that call, on every resource where a\n     binding naming the pool could be added, in every organization and in\n     projects outside any organization.",
      "A control attached only in the\n     pool's own organization or folders doesn't reach another organization\n     or a standalone project, so it leaves those scopes unproven.",
      "A deny on\n     what the pool's principals can access doesn't stop an administrator\n     from writing the binding.",
      "A control also says nothing about bindings\n     written before it took effect, so those scopes still need a search\n     that shows no such binding remains.",
      "Hold the cutover when neither is available, even after a successful\n   search of every scope you know of and a clean look-back. A control that\n   reaches only the pool's own organization doesn't count.",
      # The look-back only finds observed repositories. It keeps the alert's
      # last line, so repositories already refused don't come back, and an
      # exchange with no grant becomes a refusal once the inventory says so.
      "run the\n   alert's query, with its last line, over everything the log bucket\n   retains, not only 24 hours.",
      "The last line leaves out both the proposed\n   list and `refused_repositories`",
      "unless the inventory confirms the repository needs\n   no grant: then add it to `refused_repositories` as an intentional\n   refusal.",
      # Continuous coverage is required for the 24-hour window only. An
      # older gap limits the look-back but doesn't hold the cutover, and an
      # older match still has to be reconciled.
      "Checks 3 to 5 have to hold for the 24-hour window only.",
      "An\n   older gap doesn't hold the cutover. It only limits what the look-back\n   can find, and a match in older retained entries still has to be\n   reconciled.",
    ] : strcontains(file("${path.module}/README.md"), want)])
    error_message = "the README's cutover checklist must hold all six checks: no matches, the known workflows' exchanges, routing, log views, and continuous ADMIN_READ audit coverage (sts and allServices at the project and every ancestor, their Admin Activity history, and no project or folder move) with a restart-on-gap rule; move history from the project's and each ancestor folder's own logs, including parent-changing UpdateProject, searched under every method spelling, with an unclear parent change counted as a gap; and an unconditional inventory of every grant naming the pool (direct and attribute grants, service account bindings, and the workflows behind whole-pool grants, with their reusable-workflow callers and provider values resolved) in every scope with grants, holding the cutover without an authoritative scope inventory or an enforced bound on SetIamPolicy writes in every scope (external organizations and standalone projects included), either of which must also account for bindings that predate it by a search of each omitted scope, since neither searches nor the exchange log prove scope coverage and a control confined to the pool's organization doesn't count; a look-back over everything retained that keeps the alert's last line only finds repositories on neither list, and one with no grant becomes a refusal only once the inventory confirms it; continuous coverage is required for the 24-hour window only, and an older gap limits the look-back without holding the cutover"
  }
}

# A pool that already enforces a list can stage a narrower one.
run "works_alongside_an_applied_allowlist" {
  command = apply
  variables {
    allowed_repositories  = ["example-org/repo-b", "example-org/repo.a", "example-org/repo-c"]
    proposed_repositories = ["example-org/repo-b", "example-org/repo.a"]
  }
  assert {
    condition     = length(google_monitoring_alert_policy.unlisted_exchange) == 1 && length(google_monitoring_alert_policy.refused_exchange) == 1
    error_message = "a pool with both lists must get both alerts"
  }
}

run "proposed_list_without_refusal_alert_rejected" {
  command = plan
  variables {
    refusal_alert = null
  }
  expect_failures = [var.proposed_repositories]
}

run "proposed_repository_from_another_org_rejected" {
  command = plan
  variables {
    proposed_repositories = ["other-org/repo-a"]
  }
  expect_failures = [var.proposed_repositories]
}

# The character class is what keeps regex metacharacters out of the filter's
# exclusion group, which escapes only ".". "example-org/x|.*" would exclude
# every subject, so the alert could never fire.
run "proposed_repository_with_a_metacharacter_rejected" {
  command = plan
  variables {
    proposed_repositories = ["example-org/repo|.*"]
  }
  expect_failures = [var.proposed_repositories]
}

run "refused_repository_with_a_metacharacter_rejected" {
  command = plan
  variables {
    refused_repositories = ["example-org/repo|.*"]
  }
  expect_failures = [var.refused_repositories]
}

run "refused_repository_from_another_org_rejected" {
  command = plan
  variables {
    refused_repositories = ["other-org/repo-a"]
  }
  expect_failures = [var.refused_repositories]
}
