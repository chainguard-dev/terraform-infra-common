# `github-wif-provider`

This module sets up a Google Workload Identity Pool and Provider that are set up
to project the GitHub token's claims into attributes in a way that the
[`github-gsa`](../github-gsa/README.md) can match to authorize access.  For
examples of how these are used together see the `github-gsa` README.

By default the provider accepts a token from any repository in `github_org`.
Set `allowed_repositories` to every repository that binds a service account in
the pool, so tokens from other repositories in the org cannot exchange into it.
Setting `github_org_id` also pins the numeric organization ID. Adding either to
a live pool takes effect for every token exchange as soon as it is applied, so
derive the list from the pool's STS `ExchangeToken` audit logs first.

Set `refusal_alert` with either input. It creates an alert policy that fires
when STS refuses a `github_org` repository's token at the attribute condition,
so a repository missing from `allowed_repositories` pages its channels instead
of failing CI silently. It defaults to `null`, which creates no alert. The alert reads the project's Data Access audit log,
so it fires only when `DATA_READ` audit logs are on for `sts.googleapis.com`
(or `allServices`) in `project_id`.

```hcl
module "github_wif" {
  source = "chainguard-dev/common/infra//modules/github-wif-provider"

  project_id           = var.project_id
  name                 = "${var.project_id}-pool"
  github_org           = "chainguard-dev"
  allowed_repositories = ["chainguard-dev/mono"]

  refusal_alert = {
    notification_channels = ["projects/${var.project_id}/notificationChannels/1234567890"]
    owner                 = "Infrastructure Engineering"
    terraform_root        = "chainguard-dev/mono env/example/iac/050-bootstrap-wif"
  }
}
```

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_google"></a> [google](#requirement\_google) | >= 8.7.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | >= 8.7.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [google_iam_workload_identity_pool.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iam_workload_identity_pool) | resource |
| [google_iam_workload_identity_pool_provider.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iam_workload_identity_pool_provider) | resource |
| [google_monitoring_alert_policy.refused_exchange](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_allowed_repositories"></a> [allowed\_repositories](#input\_allowed\_repositories) | Repositories ("<github\_org>/<repo>") whose tokens this pool accepts. List every repository that binds a service account in this pool. Empty keeps the org-wide condition. | `list(string)` | `[]` | no |
| <a name="input_github_org"></a> [github\_org](#input\_github\_org) | The GitHub organizantion to grant access to. Eg: 'chainguard-dev'. | `string` | n/a | yes |
| <a name="input_github_org_id"></a> [github\_org\_id](#input\_github\_org\_id) | Numeric ID of github\_org (for example '123456789'). When set, the provider also requires assertion.repository\_owner\_id to match, so a different organization that later takes the github\_org name is rejected. Empty skips the check. | `string` | `""` | no |
| <a name="input_name"></a> [name](#input\_name) | The name to give the provider pool. | `string` | n/a | yes |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | Deprecated: has no effect. No resource reads it. Retained so existing callers do not break. The refusal alert routes to refusal\_alert.notification\_channels. | `list(string)` | `[]` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | n/a | `string` | n/a | yes |
| <a name="input_refusal_alert"></a> [refusal\_alert](#input\_refusal\_alert) | Creates an alert policy that fires when STS refuses a github\_org repository's token at this provider's attribute\_condition. notification\_channels are full projects/PROJECT/notificationChannels/CHANNEL names. owner is who the alert's documentation says to escalate to, for example "Infrastructure Engineering". terraform\_root is where the documentation says to fix allowed\_repositories, for example "chainguard-dev/mono env/dev-eco/iac/050-bootstrap-wif". Null creates no alert. Set it whenever allowed\_repositories or github\_org\_id is set: otherwise a repository missing from the list surfaces only as a failed CI job. The alert fires only when Data Access audit logs are on for sts.googleapis.com in project\_id. | <pre>object({<br/>    notification_channels = list(string)<br/>    owner                 = string<br/>    terraform_root        = string<br/>  })</pre> | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_pool_name"></a> [pool\_name](#output\_pool\_name) | n/a |
<!-- END_TF_DOCS -->
