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
of failing CI silently. It defaults to `null`, which creates no alert. The alert
reads the project's Data Access audit log, where STS records `ExchangeToken` as
`ADMIN_READ`, so it fires only when `ADMIN_READ` audit logs are on for
`sts.googleapis.com` (or `allServices`) in `project_id`. `DATA_READ` alone
records no exchanges.

Before applying `allowed_repositories` to a live pool, stage it as
`proposed_repositories` (with `refusal_alert` set). The provider stays org-wide,
and a warning alert fires whenever STS accepts a token from a repository the
proposed list leaves out, which is a token the list would refuse once applied.
A repository that exchanges tokens but relies on nothing in the pool can go in
`refused_repositories` instead: the alert stops matching it, and it never
joins the allowlist. Accepted exchanges are in the same Data Access audit log,
so the same audit-log requirement applies. Apply the list as
`allowed_repositories` only when every check in the
[cutover checklist](#cutover-checklist) holds.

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

## Cutover checklist

Apply `proposed_repositories` as `allowed_repositories` only when all six
hold: checks 1 to 5 for the last 24 hours, and check 6 however quiet the alert
has been. The pre-deny alert's notification links here.

1. The alert's query shows no matches.
2. The same query without its last line shows the pool's known workflows
   exchanging tokens throughout those 24 hours.
3. Routing kept every entry: no exclusion on the `_Default` sink, and no other
   sink that routes `project_id`'s Data Access entries away, drops any
   `sts.googleapis.com` entry in the window.
4. The query read every entry: the Logs Explorer scope includes the log bucket
   that stores those entries, through a
   [log view](https://cloud.google.com/logging/docs/logs-views) whose filter
   keeps every `sts.googleapis.com` entry, such as the bucket's `_AllLogs`
   view or a view with no filter. `gcloud logging views list --bucket=<bucket>
   --location=<location> --project=<project>` shows each view's filter.
5. The STS `ADMIN_READ` Data Access audit configuration covered the whole
   window, with no gap. Check 2 catches logging that was off or turned on
   partway, but a known workflow exchanging often still leaves entries in a
   window whose coverage lapsed for only part of it, so a repository that
   exchanged only in that lapse shows nothing. The effective configuration
   is inherited, so the project's own policy isn't enough: a project that
   inherits `ADMIN_READ` can move into a folder without it for an hour and
   back, leaving its own config and every one of its `SetIamPolicy` deltas
   unchanged. For the whole 24 hours, establish all of:
   - **Every scope.** `gcloud projects get-ancestors <project>` lists the
     project, its folders and the organization. At each of them, read the
     `auditConfigs` for both `sts.googleapis.com` and `allServices`
     (`gcloud projects get-iam-policy`, `gcloud resource-manager folders
     get-iam-policy`, `gcloud organizations get-iam-policy`, each with
     `--format='json(auditConfigs)'`). Together they must log `ADMIN_READ`,
     with no `exemptedMembers`: an exempted
     principal's exchanges are never logged.
   - **No change at any scope.** At the project and every ancestor, an Admin
     Activity query for `SetIamPolicy` with an `auditConfigDeltas` change
     ([IAM policy history](https://docs.cloud.google.com/iam/docs/review-iam-policy-history))
     returns nothing in the window.
   - **No move.** Read move history from the Admin Activity log of the
     project and of each ancestor folder, for the whole window. A folder's
     own move is recorded in that folder's log, which an
     organization-scope query doesn't search
     ([default log scopes](https://docs.cloud.google.com/logging/docs/log-scope/create-and-manage#about-log-scopes)).
     Query each source, or use an aggregated sink or log scope that you've
     confirmed covers every one of them for the whole window. Look for
     `MoveProject` and `MoveFolder`, and for `UpdateProject` calls that
     change the project's parent: the documented
     [v1 `projects.update` migration](https://docs.cloud.google.com/resource-manager/docs/perform-migration#api)
     moves a project that way. An entry's `protoPayload.methodName` may use
     the short name or a versioned spelling such as
     `cloudresourcemanager.v3.projects.move`,
     `cloudresourcemanager.v3.folders.move` or
     `cloudresourcemanager.v1.projects.update`
     ([Resource Manager audit methods](https://docs.cloud.google.com/resource-manager/docs/audit-logging#audited-operations)),
     so search on every form at once:

     ```
     log_id("cloudaudit.googleapis.com/activity")
     protoPayload.serviceName="cloudresourcemanager.googleapis.com"
     protoPayload.methodName=~"(?i)(MoveProject|MoveFolder|UpdateProject|projects\.move|folders\.move|projects\.update)$"
     ```

     None may move the project or any ancestor folder in the window, so the
     ancestor list above held throughout. An `UpdateProject` entry whose
     effect on the parent you can't tell from its request and response is a
     gap.

   Restart the 24 hours after any gap, or if continuous coverage can't be
   shown: any of this evidence unavailable, such as a scope whose policy or
   Admin Activity log you can't read, counts as a gap.
6. The proposed list is reconciled with every grant that names the pool, even
   if the alert never fired. The alert finds a grant only through an exchange
   it matched, so a workflow that runs less often than once in the window,
   such as a weekly release, leaves nothing to match and still fails its next
   exchange after cutover. A lint that matches pools within one Terraform
   directory misses grants made in other roots. List every binding that names
   the pool, on any resource and on service accounts, in every scope where
   the pool has grants:

   ```
   gcloud asset search-all-iam-policies --scope=organizations/<org-id> \
     --query='policy:"workloadIdentityPools/<pool-id>/"'
   ```

   The search covers only the scope it names, and a pool's principals can be
   granted in another organization or in a project outside any organization.
   Run it once for each such scope, with `--scope=organizations/<id>`,
   `folders/<id>` or `projects/<id>`.

   Searching every scope you know of doesn't prove the list of scopes is
   complete. Any project, in any organization, can grant the pool's
   principals, and nothing on the pool's side bounds where that happens.
   The pool's STS log doesn't prove it either. An exchange records the
   provider and the caller before any resource is used, not the scope that
   grants access, so a known binding can hide a grant in another scope. A
   workflow can also run on schedule for longer than the bucket retains
   while authenticating only for a release, leaving no exchange at all.
   Scope coverage therefore needs evidence that doesn't come from searches
   or exchanges. Either kind below qualifies only if it covers both the
   grants that already exist and the ones that could be written later, in
   every organization and in projects outside any organization. One of:
   - **An authoritative inventory of granting scopes**: a record, kept by
     whoever controls the grants, of every scope where the pool's principals
     are or can be granted, with the means to keep a grant out of any scope
     it doesn't list. That means only stops new grants. The inventory also
     has to account for bindings written before it, or before the
     restriction it relies on, took effect: a scope it omits, external or
     standalone included, needs a search that shows no binding naming the
     pool remains there. An inventory of where grants can be written today
     doesn't show that an older grant is gone.
   - **An enforced bound on where grants can be written**: a binding is
     written by a `SetIamPolicy` call on the resource that receives it, so
     the evidence is a control on that call, on every resource where a
     binding naming the pool could be added, in every organization and in
     projects outside any organization. A control attached only in the
     pool's own organization or folders doesn't reach another organization
     or a standalone project, so it leaves those scopes unproven. A deny on
     what the pool's principals can access doesn't stop an administrator
     from writing the binding. A control also says nothing about bindings
     written before it took effect, so those scopes still need a search
     that shows no such binding remains.

   Hold the cutover when neither is available, even after a successful
   search of every scope you know of and a clean look-back. A control that
   reaches only the pool's own organization doesn't count.

   Still use the look-back to find repositories that exchanged: run the
   alert's query, with its last line, over everything the log bucket
   retains, not only 24 hours. The last line leaves out both the proposed
   list and `refused_repositories`, so every match is a repository on
   neither. A match with a binding in the inventoried scopes goes on the
   proposed list. A match with none is a scope the inventory missed, which
   voids the inventory, unless the inventory confirms the repository needs
   no grant: then add it to `refused_repositories` as an intentional
   refusal. Checks 3 to 5 have to hold for the 24-hour window only. An
   older gap doesn't hold the cutover. It only limits what the look-back
   can find, and a match in older retained entries still has to be
   reconciled.

   Then, for each binding:
   - **A direct subject or attribute grant**
     (`principal://…/subject/…`, `principalSet://…/attribute.*/…`): the
     repository it names is on the proposed list, or in
     `refused_repositories` after you've confirmed nothing needs it.
   - **A service account binding** (`roles/iam.workloadIdentityUser` on a
     service account, such as a `github-gsa` one): the same, for each
     principal it names.
   - **A whole-pool grant** (`principalSet://…/workloadIdentityPools/<pool-id>/*`):
     list the workflows that use it, from the workflow files that name the
     pool's provider, and put each one's repository on the proposed list. A
     binding ending in `/*` names no repository. A workflow file may also
     take the provider from a value rather than naming it, such as a reusable
     workflow's `workload_identity_provider: ${{ inputs.workload_identity_provider }}`,
     or a repository, environment or organization variable. Follow each such
     workflow to every caller, and resolve the value the caller passes, so
     each repository that can reach the pool is known.

   Don't cut over while any of this is unresolved: a scope you can't search,
   no authoritative scope inventory and no enforced bound, a binding you
   can't map to repositories, or a caller or provider value you can't
   resolve. A repository the inventory adds restarts the 24 hours.

Check 2 rules out a quiet window caused by audit logs that are off or were
turned on partway through it. Checks 3 and 4 rule out one that a filter
causes. An exclusion, a sink or a view filter that matches only some
repositories' entries hides their exchanges while the known workflows still
appear, and a scope can reach the right bucket through a view that drops them.
Check 5 rules out a brief coverage gap that check 2 misses,
including one an ancestor's policy or a project or folder move causes, and an
audit exemption that keeps a principal's exchanges out of the log. Check 6
covers what no 24-hour window can show: a repository that relies on the pool
but didn't exchange a token in it.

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
| [google_monitoring_alert_policy.unlisted_exchange](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_allowed_repositories"></a> [allowed\_repositories](#input\_allowed\_repositories) | Repositories ("<github\_org>/<repo>") whose tokens this pool accepts. List every repository that binds a service account in this pool. Empty keeps the org-wide condition. | `list(string)` | `[]` | no |
| <a name="input_github_org"></a> [github\_org](#input\_github\_org) | The GitHub organizantion to grant access to. Eg: 'chainguard-dev'. | `string` | n/a | yes |
| <a name="input_github_org_id"></a> [github\_org\_id](#input\_github\_org\_id) | Numeric ID of github\_org (for example '123456789'). When set, the provider also requires assertion.repository\_owner\_id to match, so a different organization that later takes the github\_org name is rejected. Empty skips the check. | `string` | `""` | no |
| <a name="input_name"></a> [name](#input\_name) | The name to give the provider pool. | `string` | n/a | yes |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | Deprecated: has no effect. No resource reads it. Retained so existing callers do not break. The refusal alert routes to refusal\_alert.notification\_channels. | `list(string)` | `[]` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | n/a | `string` | n/a | yes |
| <a name="input_proposed_repositories"></a> [proposed\_repositories](#input\_proposed\_repositories) | The allowed\_repositories a pool is about to take, before it is applied. Creates a warning alert, routed like refusal\_alert, when STS accepts a token from a repository on neither this list nor refused\_repositories. Apply the list as allowed\_repositories only after every check in the README's cutover checklist holds, including its inventory of the grants that name the pool: no matches alone is not enough, since missing or filtered audit entries also show none. Empty creates no alert. Requires refusal\_alert, and ADMIN\_READ Data Access audit logs on for sts.googleapis.com in project\_id. | `list(string)` | `[]` | no |
| <a name="input_refusal_alert"></a> [refusal\_alert](#input\_refusal\_alert) | Creates an alert policy that fires when STS refuses a github\_org repository's token at this provider's attribute\_condition. notification\_channels are full projects/PROJECT/notificationChannels/CHANNEL names. owner is who the alert's documentation says to escalate to, for example "Infrastructure Engineering". terraform\_root is where the documentation says to fix allowed\_repositories, for example "chainguard-dev/mono env/dev-eco/iac/050-bootstrap-wif". Null creates no alert. Set it whenever allowed\_repositories or github\_org\_id is set: otherwise a repository missing from the list surfaces only as a failed CI job. The alert fires only when ADMIN\_READ Data Access audit logs are on for sts.googleapis.com in project\_id. Planning fails if owner and terraform\_root are long enough that an alert's documentation would not fit in a Slack notification. | <pre>object({<br/>    notification_channels = list(string)<br/>    owner                 = string<br/>    terraform_root        = string<br/>  })</pre> | `null` | no |
| <a name="input_refused_repositories"></a> [refused\_repositories](#input\_refused\_repositories) | Repositories ("<github\_org>/<repo>") that exchange tokens in this pool but rely on nothing in it, which the operator has decided the allowlist will refuse. The pre-deny alert stops matching them, so its 24 hours with no matches can pass. They never join the allowlist. | `list(string)` | `[]` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_pool_name"></a> [pool\_name](#output\_pool\_name) | n/a |
<!-- END_TF_DOCS -->
