# Pages when STS refuses a token from a github_org repository at this
# provider's attribute_condition. Without it, a repository missing from
# allowed_repositories shows up only as a CI job that can't authenticate.
#
# STS writes refusals to the project's Data Access audit log, where it records
# ExchangeToken as ADMIN_READ, so this fires only when ADMIN_READ audit logs
# are on for sts.googleapis.com (or allServices) in project_id.

locals {
  # STS serves ExchangeToken at both v1 and v1beta, and logs each under its own
  # method name.
  sts_exchange_token_method_clause = "protoPayload.methodName=(\"google.identity.sts.v1.SecurityTokenService.ExchangeToken\" OR \"google.identity.sts.v1beta.SecurityTokenService.ExchangeToken\")"

  # A refused token has no mapped principal, so the repository comes from
  # GitHub's subject claim: repo:<owner>/<repo>:<context> by default, or
  # repo:<owner>@<id>/<repo>@<id>:<context> with immutable subjects. The clause
  # leaves out tokens from forks and other organizations. The repository_owner
  # clause refuses those whatever allowed_repositories holds, and forks that
  # run these repositories' workflows send them routinely.
  refusal_filter_template = join("\n", [
    "log_id(\"cloudaudit.googleapis.com/data_access\")",
    "protoPayload.serviceName=\"sts.googleapis.com\"",
    local.sts_exchange_token_method_clause,
    "protoPayload.resourceName=\"@@PROVIDER@@\"",
    "protoPayload.status.message:\"attribute condition\"",
    "protoPayload.authenticationInfo.principalSubject=~\"^repo:${replace(var.github_org, ".", "[.]")}(@[0-9]+)?/\"",
  ])

  refusal_filter       = replace(local.refusal_filter_template, "@@PROVIDER@@", google_iam_workload_identity_pool_provider.this.name)
  refusal_filter_bound = replace(local.refusal_filter_template, "@@PROVIDER@@", local.provider_name_bound)

  # urlencode writes a space as "+", which the console's ;query= segment reads
  # literally, so spaces are written as %20.
  logs_url_prefix        = "https://console.cloud.google.com/logs/query;query="
  logs_url_suffix        = ";duration=P7D?project=${var.project_id}"
  refusal_logs_url       = "${local.logs_url_prefix}${replace(urlencode(local.refusal_filter), "+", "%20")}${local.logs_url_suffix}"
  refusal_logs_url_bound = "${local.logs_url_prefix}${replace(urlencode(local.refusal_filter_bound), "+", "%20")}${local.logs_url_suffix}"

  # A listed repository is refused when the applied condition differs from
  # Terraform, for example before the root that lists it has applied, or, with
  # github_org_id set, when another organization holds the github_org name.
  refusal_listed_step = "compare the applied `attributeCondition` (`gcloud iam workload-identity-pools providers describe github-provider --workload-identity-pool=${var.name} --location=global --project=${var.project_id}`) with Terraform, and escalate to ${try(var.refusal_alert.owner, "")}.${var.github_org_id == "" ? "" : " If they match, the organization-ID clause refused it: a different organization holds the `${var.github_org}` name. Treat it as a security incident, and bring in the security team."}"

  refusal_label_ref        = "$${log.extracted_label.repository}"
  refusal_subject          = "GitHub WIF refused ${var.github_org}/${local.refusal_label_ref} in pool ${var.name}"
  refusal_content_template = <<-EOT
    **What fired:** STS refused a GitHub Actions token from `${var.github_org}/${local.refusal_label_ref}` at the attribute condition of pool `${var.name}` in project `${var.project_id}`. That workflow got no Google credentials, so its job failed and whatever it deploys or releases did not run.

    **Troubleshooting:**
    1. Open the refusals in [Logs Explorer](@@LOGS_URL@@) and match `principalSubject` and the time to the failed run.
    2. Likely cause: the repository binds a service account in this pool (`github-gsa`, or a `principalSet://` member) but is missing from `allowed_repositories` in `${try(var.refusal_alert.terraform_root, "")}`.
    3. Fix: add `${var.github_org}/${local.refusal_label_ref}` to `allowed_repositories` there, apply that root, and re-run the workflow.
    4. If the repository binds nothing in this pool, the condition is working: don't add it. Escalate to ${try(var.refusal_alert.owner, "")} and the security team.
    5. If the repository is already listed, ${local.refusal_listed_step}
  EOT
  refusal_content          = replace(local.refusal_content_template, "@@LOGS_URL@@", local.refusal_logs_url)
  refusal_content_bound    = replace(local.refusal_content_template, "@@LOGS_URL@@", local.refusal_logs_url_bound)

  # Slack replaces a notification longer than 3000 characters with a notice
  # that the text was omitted. Both alerts size their subject and
  # documentation against this budget, which leaves room for the policy name
  # and the rest of the message, with each label at its longest when
  # Monitoring fills it in. Here the label is a repository name, at most 100
  # characters; split counts its uses in the content, plus one for the
  # subject's.
  #
  # The pool's and provider's names hold the project number, which a new
  # project only has after apply, so a check on them would wait until the
  # pool and provider exist. The budgets are sized instead with the longest
  # number a project can have, an int64 of at most 19 digits, and decided at
  # plan. URL-encoding leaves a digit's length alone, so this bounds the
  # real rendering.
  #
  # Slack counts characters, which length() doesn't: it counts grapheme
  # clusters, so a letter followed by thousands of combining marks counts as
  # one. regexall("(?s).", s) matches once per Unicode code point. Monitoring
  # also refuses documentation content over 10,240 bytes of UTF-8, which a
  # value within the character budget can pass with multi-byte characters.
  # base64encode encodes the UTF-8 bytes, so the byte count is three per four
  # base64 characters, less the padding.
  slack_budget          = 2700
  content_bytes_limit   = 10240
  pool_name_bound       = "projects/${join("", [for i in range(19) : "9"])}/locations/global/workloadIdentityPools/${var.name}"
  provider_name_bound   = "${local.pool_name_bound}/providers/${local.provider_id}"
  refusal_worst         = length(regexall("(?s).", local.refusal_subject)) + length(regexall("(?s).", local.refusal_content_bound)) + (100 - length(regexall("(?s).", local.refusal_label_ref))) * length(split(local.refusal_label_ref, local.refusal_content_bound))
  refusal_content_b64   = base64encode(local.refusal_content_bound)
  refusal_content_bytes = length(local.refusal_content_b64) / 4 * 3 - length(regexall("=", local.refusal_content_b64))
}

resource "google_monitoring_alert_policy" "refused_exchange" {
  count = var.refusal_alert == null ? 0 : 1

  project      = var.project_id
  display_name = "GitHub WIF token refused: ${var.name}"
  combiner     = "OR"
  severity     = "ERROR"

  conditions {
    display_name = "STS refused a ${var.github_org} token at the ${var.name} attribute condition"

    condition_matched_log {
      filter = local.refusal_filter

      label_extractors = {
        # The repository name alone, without an immutable subject's @<id>.
        "repository" = "REGEXP_EXTRACT(protoPayload.authenticationInfo.principalSubject, \"^repo:[^/:]+/([^/:@]+)\")"
        "subject"    = "EXTRACT(protoPayload.authenticationInfo.principalSubject)"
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
    subject   = local.refusal_subject
    mime_type = "text/markdown"
    content   = local.refusal_content
  }

  lifecycle {
    precondition {
      condition     = local.refusal_worst <= local.slack_budget && local.refusal_content_bytes <= local.content_bytes_limit
      error_message = "The refusal alert's documentation would exceed Slack's or Monitoring's limit (${local.refusal_worst} of ${local.slack_budget} characters at the longest label, ${local.refusal_content_bytes} of ${local.content_bytes_limit} bytes): shorten refusal_alert.owner or refusal_alert.terraform_root."
    }
  }
}
