# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Warns when STS accepts a token from a repository that proposed_repositories
# and refused_repositories leave out. Once proposed_repositories is applied as
# allowed_repositories, the same token is refused and its workflow fails, so
# this finds a missing repository before the list is enforced. Like
# refused_exchange, it reads the Data Access audit log, where STS records
# ExchangeToken as ADMIN_READ, so it fires only when ADMIN_READ audit logs are
# on for sts.googleapis.com (or allServices) in project_id.

locals {
  # A repository the operator chose to refuse stays out of the allowlist but
  # must stop matching, or the 24 hours with no matches never come. A repository
  # name may contain ".", which a regular expression reads as any character.
  predeny_repositories = join("|", [for r in sort(distinct(concat(var.proposed_repositories, var.refused_repositories))) : replace(r, ".", "[.]")])

  # Every ExchangeToken entry carries a status, empty when STS accepted the
  # token, so "NOT protoPayload.status:*" matches nothing. A refusal sets a code.
  predeny_accepted_filter_template = join("\n", [
    "log_id(\"cloudaudit.googleapis.com/data_access\")",
    "protoPayload.serviceName=\"sts.googleapis.com\"",
    local.sts_exchange_token_method_clause,
    "protoPayload.resourceName=\"@@PROVIDER@@\"",
    "NOT protoPayload.status.code:*",
  ])

  # The repository comes from the mapped principal, not from GitHub's subject
  # claim. STS logs google.subject there, which main.tf builds from
  # workflow_ref as <owner>/<repo>/<workflow file>|<ref>: the same name
  # assertion.repository holds for the allowlist, whatever form the subject
  # claim takes. GitHub's immutable subject (repo:<owner>@<id>/<repo>@<id>:...)
  # and a customized one change only sub. An entry with no mapped principal
  # fails the regular expression, so it fires rather than passing unseen.
  #
  # The prefix walks the principal's fixed path, one segment per name, so the
  # repository is always the two segments after the pool's own /subject/. A
  # pool, owner, repository or branch named "subject" can't move it.
  # resourceName already pins the pool, so its segments are matched as
  # [^/]+ to keep the console link short.
  predeny_principal_prefix = "^principal://[^/]+/projects/[^/]+/locations/[^/]+/workloadIdentityPools/[^/]+/subject/"
  predeny_filter_template  = "${local.predeny_accepted_filter_template}\nNOT protoPayload.metadata.mapped_principal=~\"${local.predeny_principal_prefix}(${local.predeny_repositories})/\""
  predeny_accepted_filter  = replace(local.predeny_accepted_filter_template, "@@PROVIDER@@", google_iam_workload_identity_pool_provider.this.name)
  predeny_filter           = replace(local.predeny_filter_template, "@@PROVIDER@@", google_iam_workload_identity_pool_provider.this.name)

  # Each URL and document is also rendered with the bound names (see
  # slack_budget). The budget and the link choice read those, so both are
  # decided at plan. The links open on the cutover's 24-hour window; the
  # refusal alert's links keep their 7-day look-back.
  predeny_logs_url_suffix    = ";duration=P1D?project=${var.project_id}"
  predeny_full_url           = "${local.logs_url_prefix}${replace(urlencode(local.predeny_filter), "+", "%20")}${local.predeny_logs_url_suffix}"
  predeny_accepted_url       = "${local.logs_url_prefix}${replace(urlencode(local.predeny_accepted_filter), "+", "%20")}${local.predeny_logs_url_suffix}"
  predeny_full_url_bound     = "${local.logs_url_prefix}${replace(urlencode(replace(local.predeny_filter_template, "@@PROVIDER@@", local.provider_name_bound)), "+", "%20")}${local.predeny_logs_url_suffix}"
  predeny_accepted_url_bound = "${local.logs_url_prefix}${replace(urlencode(replace(local.predeny_accepted_filter_template, "@@PROVIDER@@", local.provider_name_bound)), "+", "%20")}${local.predeny_logs_url_suffix}"

  # The notification's last step links the module README's cutover checklist
  # rather than repeating it: the checks don't fit Slack's budget.
  cutover_checklist_url = "https://github.com/chainguard-dev/terraform-infra-common/blob/main/modules/github-wif-provider/README.md#cutover-checklist"

  predeny_label_ref        = "$${log.extracted_label.repository}"
  predeny_subject          = "GitHub WIF accepted unlisted ${local.predeny_label_ref} in pool ${var.name}"
  predeny_content_template = <<-EOT
    **What fired:** STS accepted a GitHub Actions token from `${local.predeny_label_ref}` in pool `${var.name}` (project `${var.project_id}`), a repository on neither `proposed_repositories` nor `refused_repositories`. Nothing has failed yet. Once the list is applied as `allowed_repositories`, this repository's workflows lose their Google credentials.

    **Troubleshooting:**
    1. Open the exchanges in [Logs Explorer](@@LOGS_URL@@). `metadata.mapped_principal` ends in `<owner>/<repo>/<workflow file>|<ref>`.@@LINK_NOTE@@
    2. Look for members of this pool that name the repository (a `github-gsa` service account, `principalSet://…/attribute.*/<owner>/<repo>…` or `principal://…/subject/<owner>/<repo>/…`) and grants to the whole pool (`principalSet://…/workloadIdentityPools/${var.name}/*`). If it relies on one, add it to `proposed_repositories` in `${try(var.refusal_alert.terraform_root, "")}` and apply. The 24 hours restart.
    3. If it relies on none, enforcing the list refuses it, as intended. Add it to `refused_repositories` there, and tell its owners their workflow will lose these credentials. Escalate to ${try(var.refusal_alert.owner, "")} if unsure.
    4. Don't apply `allowed_repositories` until all six checks in the [cutover checklist](${local.cutover_checklist_url}) hold, not only @@QUERY@@ showing no matches.
  EOT

  predeny_link_note         = " This link shows all accepted exchanges, since the full filter is too long for it; the alert policy's condition holds the full filter."
  predeny_doc_full_text     = replace(replace(local.predeny_content_template, "@@LINK_NOTE@@", ""), "@@QUERY@@", "the query above")
  predeny_doc_accepted_text = replace(replace(local.predeny_content_template, "@@LINK_NOTE@@", local.predeny_link_note), "@@QUERY@@", "the alert policy's condition filter")

  predeny_doc_full           = replace(local.predeny_doc_full_text, "@@LOGS_URL@@", local.predeny_full_url)
  predeny_doc_accepted       = replace(local.predeny_doc_accepted_text, "@@LOGS_URL@@", local.predeny_accepted_url)
  predeny_doc_full_bound     = replace(local.predeny_doc_full_text, "@@LOGS_URL@@", local.predeny_full_url_bound)
  predeny_doc_accepted_bound = replace(local.predeny_doc_accepted_text, "@@LOGS_URL@@", local.predeny_accepted_url_bound)

  # Slack replaces a notification longer than 3000 characters with a notice
  # that the text was omitted. The budget leaves room for the policy name and
  # the rest of the message around the subject and documentation, which is
  # sized here at its longest: Monitoring fills in the label when it sends the
  # notification, and a GitHub owner name is at most 39 characters and a
  # repository name at most 100. split counts the label's uses in the content,
  # plus one for the subject's. Characters are code points, and each rendering
  # must also fit Monitoring's byte limit (see slack_budget).
  predeny_slack_budget   = local.slack_budget
  predeny_label_growth   = 140 - length(regexall("(?s).", local.predeny_label_ref))
  predeny_subject_chars  = length(regexall("(?s).", local.predeny_subject))
  predeny_full_worst     = local.predeny_subject_chars + length(regexall("(?s).", local.predeny_doc_full_bound)) + local.predeny_label_growth * length(split(local.predeny_label_ref, local.predeny_doc_full_bound))
  predeny_accepted_worst = local.predeny_subject_chars + length(regexall("(?s).", local.predeny_doc_accepted_bound)) + local.predeny_label_growth * length(split(local.predeny_label_ref, local.predeny_doc_accepted_bound))
  predeny_full_b64       = base64encode(local.predeny_doc_full_bound)
  predeny_accepted_b64   = base64encode(local.predeny_doc_accepted_bound)
  predeny_full_bytes     = length(local.predeny_full_b64) / 4 * 3 - length(regexall("=", local.predeny_full_b64))
  predeny_accepted_bytes = length(local.predeny_accepted_b64) / 4 * 3 - length(regexall("=", local.predeny_accepted_b64))
  predeny_full_fits      = local.predeny_full_worst <= local.predeny_slack_budget && local.predeny_full_bytes <= local.content_bytes_limit
  predeny_accepted_fits  = local.predeny_accepted_worst <= local.predeny_slack_budget && local.predeny_accepted_bytes <= local.content_bytes_limit

  # The link carries the whole filter only while that rendering fits.
  predeny_link_is_full = local.predeny_full_fits
  predeny_content      = local.predeny_link_is_full ? local.predeny_doc_full : local.predeny_doc_accepted
  predeny_logs_url     = local.predeny_link_is_full ? local.predeny_full_url : local.predeny_accepted_url
}

resource "google_monitoring_alert_policy" "unlisted_exchange" {
  count = length(var.proposed_repositories) == 0 ? 0 : 1

  project      = var.project_id
  display_name = "GitHub WIF token from an unlisted repository: ${var.name}"
  combiner     = "OR"
  severity     = "WARNING"

  conditions {
    display_name = "STS accepted a token from a repository outside the ${var.name} proposed allowlist"

    condition_matched_log {
      filter = local.predeny_filter

      label_extractors = {
        "repository" = "REGEXP_EXTRACT(protoPayload.metadata.mapped_principal, \"${local.predeny_principal_prefix}([^/]+/[^/]+)/\")"
      }
    }
  }

  alert_strategy {
    # The minimums for a log-match condition.
    notification_rate_limit {
      period = "300s"
    }
    auto_close = "1800s"
  }

  notification_channels = var.refusal_alert.notification_channels

  documentation {
    subject   = local.predeny_subject
    mime_type = "text/markdown"
    content   = local.predeny_content
  }

  lifecycle {
    precondition {
      condition     = local.predeny_link_is_full || local.predeny_accepted_fits
      error_message = "The pre-deny alert's documentation would exceed Slack's or Monitoring's limit even with the short link (${local.predeny_accepted_worst} of ${local.predeny_slack_budget} characters at the longest label, ${local.predeny_accepted_bytes} of ${local.content_bytes_limit} bytes): shorten refusal_alert.owner or refusal_alert.terraform_root."
    }
  }
}
