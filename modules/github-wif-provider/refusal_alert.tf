# Pages when STS refuses a token from a github_org repository at this
# provider's attribute_condition. Without it, a repository missing from
# allowed_repositories shows up only as a CI job that can't authenticate.
#
# STS writes refusals to the project's Data Access audit log, so this fires
# only when DATA_READ audit logs are on for sts.googleapis.com (or
# allServices) in project_id.

locals {
  # The subject clause matches GitHub's default subject claim,
  # repo:<owner>/<repo>:<context>. It leaves out tokens from forks and other
  # organizations. The repository_owner clause refuses those whatever
  # allowed_repositories holds, and forks that run these repositories'
  # workflows send them routinely.
  refusal_filter = join("\n", [
    "log_id(\"cloudaudit.googleapis.com/data_access\")",
    "protoPayload.serviceName=\"sts.googleapis.com\"",
    "protoPayload.methodName=\"google.identity.sts.v1.SecurityTokenService.ExchangeToken\"",
    "protoPayload.resourceName=\"${google_iam_workload_identity_pool_provider.this.name}\"",
    "protoPayload.status.message:\"attribute condition\"",
    "protoPayload.authenticationInfo.principalSubject=~\"^repo:${var.github_org}/\"",
  ])

  # urlencode writes a space as "+", which the console's ;query= segment reads
  # literally, so spaces are written as %20.
  refusal_logs_url = "https://console.cloud.google.com/logs/query;query=${replace(urlencode(local.refusal_filter), "+", "%20")};duration=P7D?project=${var.project_id}"

  # A listed repository is refused when the applied condition differs from
  # Terraform, for example before the root that lists it has applied, or, with
  # github_org_id set, when another organization holds the github_org name.
  refusal_listed_step = "compare the applied `attributeCondition` (`gcloud iam workload-identity-pools providers describe github-provider --workload-identity-pool=${var.name} --location=global --project=${var.project_id}`) with Terraform, and escalate to ${try(var.refusal_alert.owner, "")}.${var.github_org_id == "" ? "" : " If they match, the organization-ID clause refused it: a different organization holds the `${var.github_org}` name. Treat it as a security incident, and bring in the security team."}"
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
        "repository" = "REGEXP_EXTRACT(protoPayload.authenticationInfo.principalSubject, \"^repo:([^:]+):\")"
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
    subject   = "GitHub WIF refused $${log.extracted_label.repository} in pool ${var.name}"
    mime_type = "text/markdown"
    content   = <<-EOT
      **What fired:** STS refused a GitHub Actions token from `$${log.extracted_label.repository}` at the attribute condition of pool `${var.name}` in project `${var.project_id}`. That workflow got no Google credentials, so its job failed and whatever it deploys or releases did not run.

      **Troubleshooting:**
      1. Open the refusals in [Logs Explorer](${local.refusal_logs_url}) and match `principalSubject` and the time to the failed run.
      2. Likely cause: the repository binds a service account in this pool (`github-gsa`, or a `principalSet://` member) but is missing from `allowed_repositories` in `${var.refusal_alert.terraform_root}`, for example because a new binding landed without the allowlist change.
      3. Fix: add `$${log.extracted_label.repository}` to `allowed_repositories` there, apply that root, and re-run the workflow.
      4. If the repository binds nothing in this pool, the condition is working: don't add it. Escalate to ${var.refusal_alert.owner} and the security team.
      5. If the repository is already listed, ${local.refusal_listed_step}
    EOT
  }
}
