terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
  }
}

locals {
  # 4-32 lowercase letters, digits and '-'. The alerts' Slack budgets read it
  # too, to bound the provider's name before it exists.
  provider_id = "github-provider"
}

resource "google_iam_workload_identity_pool" "this" {
  project                   = var.project_id
  workload_identity_pool_id = var.name

  // Maximum display_name length is 32 characters. 32 - len("Pool for") = 23.
  // https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iam_workload_identity_pool#display_name-1
  display_name = "Pool for ${substr(var.name, 0, min(23, length(var.name)))}"
  description  = "Pool for ${var.name}"
}

resource "google_iam_workload_identity_pool_provider" "this" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.this.workload_identity_pool_id
  workload_identity_pool_provider_id = local.provider_id
  display_name                       = "GitHub provider"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  # ref: https://cloud.google.com/iam/docs/workload-identity-federation#mapping
  # ref: https://github.com/google/cel-spec/blob/master/doc/langdef.md#list-of-standard-definitions
  attribute_mapping = {
    # Don't use the GitHub subject because it it less specific than ours, which also captures:
    #   - The pull request number via `refs/pull/N/merge`, and
    #   - The workflow file.
    # We don't include assertion.repository because it is redundant with the prefix on assertion.workflow_ref.
    # We use assertion.ref instead of the ref included in workflow_ref so that we get the PR number on pull_request_target PRs.
    "google.subject" = "assertion.workflow_ref.split('@')[0] + '|' + assertion.ref"

    # assertion.ref has one of the forms:
    #   - Branch: refs/heads/main
    #   - Pull Request: refs/pull/1/merge
    #   - Tag: refs/tags/v1.0.0
    # assertion.workflow_ref has one of the forms:
    #   - .github/workflows/secrets.yaml@refs/heads/main
    #   - .github/workflows/secrets.yaml@refs/tags/v1.0.0
    #   - .github/workflows/secrets.yaml@refs/pull/1/merge
    "attribute.exact"                        = "assertion.repository + '|' + assertion.ref + '|' + assertion.workflow_ref.split('@')[0]"
    "attribute.exactanyref"                  = "assertion.repository + '|' + assertion.workflow_ref.split('@')[0]"
    "attribute.exactanyrefanyworkflow"       = "assertion.repository"
    "attribute.exactanyworkflow"             = "assertion.repository + '|' + assertion.ref"
    "attribute.pullrequest"                  = "assertion.repository + '|' + (assertion.ref.matches('^refs/pull/[0-9]+/merge$') ? 'true' : 'false') + '|' + assertion.workflow_ref.split('@')[0]"
    "attribute.pullrequestanyworkflow"       = "assertion.repository + '|' + (assertion.ref.matches('^refs/pull/[0-9]+/merge$') ? 'true' : 'false')"
    "attribute.pullrequesttarget"            = "assertion.repository + '|' + (assertion.ref == 'refs/heads/main' ? 'true' : 'false') + '|' + assertion.workflow_ref.split('@')[0]"
    "attribute.pullrequesttargetanyworkflow" = "assertion.repository + '|' + (assertion.ref == 'refs/heads/main' ? 'true' : 'false')"
    "attribute.versiontags"                  = "assertion.repository + '|' + (assertion.ref.matches('^refs/tags/v[0-9]+([.][0-9]+([.][0-9]+)?)?$') ? 'true' : 'false') + '|' + assertion.workflow_ref.split('@')[0]"
    "attribute.versiontagsanyworkflow"       = "assertion.repository + '|' + (assertion.ref.matches('^refs/tags/v[0-9]+([.][0-9]+([.][0-9]+)?)?$') ? 'true' : 'false')"

    # Event-aware forms of exact, exactanyworkflow, pullrequesttarget and
    # pullrequesttargetanyworkflow. A pull_request_target run carries its base
    # branch in assertion.ref, so the keys above cannot tell it from a push to
    # that branch, and neither can events such as workflow_run or
    # issue_comment that a pull request can trigger on the default branch.
    # These keys use event_name. The exact*event keys carry the bare ref only
    # for push, workflow_dispatch and schedule; every other event carries
    # "<event_name>:<ref>" (for example "pull_request_target:refs/heads/main"),
    # so it never matches a branch binding and keeps the event and ref it ran
    # with. A workflow that federates on another event binds that value
    # explicitly. The prt*event keys are true only for a pull_request_target
    # run against main; bind pull_request_target workflows through them.
    "attribute.exactevent"            = "assertion.repository + '|' + (assertion.event_name in ['push', 'workflow_dispatch', 'schedule'] ? assertion.ref : assertion.event_name + ':' + assertion.ref) + '|' + assertion.workflow_ref.split('@')[0]"
    "attribute.exactanyworkflowevent" = "assertion.repository + '|' + (assertion.event_name in ['push', 'workflow_dispatch', 'schedule'] ? assertion.ref : assertion.event_name + ':' + assertion.ref)"
    "attribute.prtevent"              = "assertion.repository + '|' + ((assertion.event_name == 'pull_request_target' && assertion.ref == 'refs/heads/main') ? 'true' : 'false') + '|' + assertion.workflow_ref.split('@')[0]"
    "attribute.prtanyworkflowevent"   = "assertion.repository + '|' + ((assertion.event_name == 'pull_request_target' && assertion.ref == 'refs/heads/main') ? 'true' : 'false')"
  }

  # Empty inputs drop their clause, so the default stays byte-identical to the
  # org-only condition and existing pools plan no change.
  attribute_condition = join(" && ", compact([
    "assertion.repository_owner == '${var.github_org}'",
    var.github_org_id == "" ? "" : "assertion.repository_owner_id == '${var.github_org_id}'",
    length(var.allowed_repositories) == 0 ? "" : "assertion.repository in ${jsonencode(sort(distinct(var.allowed_repositories)))}",
  ]))
}
