terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
  }
}

// Create the actual service account.
resource "google_service_account" "this" {
  project    = var.project_id
  account_id = var.name
  disabled   = var.disabled
}

locals {
  # NOTE: this module matches federated identities exclusively through the
  # provider's attribute mappings (attribute-match below). An earlier
  # regex-over-subject matcher (refPart/workflowPart/principalSubject) was
  # never consumed by any resource and was removed: it misled readers into
  # believing refspec values were regex-matched against OIDC subjects.
  #
  # event_aware swaps the four attributes that cannot tell a
  # pull_request_target run from a push to its base branch for the provider's
  # event-aware forms. Those carry the bare ref only for push,
  # workflow_dispatch and schedule, so a branch binding matches only those
  # events, and the pull_request_target forms match only runs against main.
  exact-attribute                            = var.event_aware ? "exactevent" : "exact"
  exact-any-workflow-attribute               = var.event_aware ? "exactanyworkflowevent" : "exactanyworkflow"
  pull-request-target-attribute              = var.event_aware ? "prtevent" : "pullrequesttarget"
  pull-request-target-any-workflow-attribute = var.event_aware ? "prtanyworkflowevent" : "pullrequesttargetanyworkflow"

  exact = "attribute.${local.exact-attribute}/${join("|", [
    var.repository,
    var.refspec,
    "${var.repository}/${var.workflow_ref}",
  ])}"

  exact-any-ref = "attribute.exactanyref/${join("|", [
    var.repository,
    "${var.repository}/${var.workflow_ref}",
  ])}"

  exact-any-ref-any-workflow = "attribute.exactanyrefanyworkflow/${var.repository}"

  exact-any-workflow = "attribute.${local.exact-any-workflow-attribute}/${join("|", [
    var.repository,
    var.refspec,
  ])}"

  pull-request = "attribute.pullrequest/${join("|", [
    var.repository,
    "true",
    "${var.repository}/${var.workflow_ref}",
  ])}"

  pull-request-any-workflow = "attribute.pullrequestanyworkflow/${join("|", [
    var.repository,
    "true",
  ])}"

  pull-request-target = "attribute.${local.pull-request-target-attribute}/${join("|", [
    var.repository,
    "true",
    "${var.repository}/${var.workflow_ref}",
  ])}"

  pull-request-target-any-workflow = "attribute.${local.pull-request-target-any-workflow-attribute}/${join("|", [
    var.repository,
    "true",
  ])}"

  version-tags = "attribute.versiontags/${join("|", [
    var.repository,
    "true",
    "${var.repository}/${var.workflow_ref}",
  ])}"

  version-tags-any-workflow = "attribute.versiontagsanyworkflow/${join("|", [
    var.repository,
    "true",
  ])}"

  attribute-match = var.refspec == "*" ? (
    var.workflow_ref == "*" ? (
      local.exact-any-ref-any-workflow
      ) : (
      local.exact-any-ref
    )
    ) : (
    var.refspec == "pull_request" ? (
      var.workflow_ref == "*" ? (
        local.pull-request-any-workflow
        ) : (
        local.pull-request
      )
      ) : (
      var.refspec == "pull_request_target" ? (
        var.workflow_ref == "*" ? (
          local.pull-request-target-any-workflow
          ) : (
          local.pull-request-target
        )
        ) : (
        var.refspec == "version_tags" ? (
          var.workflow_ref == "*" ? (
            local.version-tags-any-workflow
            ) : (
            local.version-tags
          )
          ) : (
          var.workflow_ref == "*" ? (
            local.exact-any-workflow
            ) : (
            local.exact
          )
        )
      )
  ))

}

locals {
  additional_selector_attributes = {
    pull_request        = "attribute.pullrequest"
    pull_request_target = "attribute.${local.pull-request-target-attribute}"
    version_tags        = "attribute.versiontags"
  }

  # also_pull_request_target adds a pull_request_target member for workflow_ref,
  # for an identity that the same workflow uses both on main and on its pull
  # requests.
  federations = concat(var.additional_federations, var.also_pull_request_target ? [{
    refspec      = "pull_request_target"
    workflow_ref = var.workflow_ref
  }] : [])

  additional_members = [
    for federation in local.federations :
    "principalSet://iam.googleapis.com/${var.wif-pool}/${lookup(local.additional_selector_attributes, federation.refspec, "attribute.${local.exact-attribute}")}/${join("|", [
      var.repository,
      contains(keys(local.additional_selector_attributes), federation.refspec) ? "true" : federation.refspec,
      "${var.repository}/${federation.workflow_ref}",
    ])}"
  ]
}

// Create the IAM binding allowing workflows to impersonate the service account.
resource "google_service_account_iam_binding" "allow-impersonation" {
  service_account_id = google_service_account.this.name
  role               = "roles/iam.workloadIdentityUser"

  members = concat([
    "principalSet://iam.googleapis.com/${var.wif-pool}/${local.attribute-match}",
  ], local.additional_members)

  # The binding grants the wildcard, so it must not plan before the policy
  # check: -target on the binding keeps this dependency, where it would prune
  # the variable's validation.
  depends_on = [terraform_data.wildcard_policy]

  lifecycle {
    precondition {
      condition     = !var.also_pull_request_target || (var.refspec == "refs/heads/main" && var.workflow_ref != "*")
      error_message = "also_pull_request_target needs refspec = \"refs/heads/main\" and a pinned workflow_ref, because a pull_request_target member matches only runs against main."
    }
    precondition {
      condition     = var.audit_workflow_ref == "" || var.workflow_ref == "*"
      error_message = "audit_workflow_ref may only be specified when workflow_ref is '*'"
    }
    precondition {
      condition     = var.audit_refspec == "" || var.refspec == "*"
      error_message = "audit_refspec may only be specified when refspec is '*'"
    }
  }
}

// The wildcard policy. A validation fails the plan on a rule known to break,
// but defers one it can't decide to apply; terraform_data.wildcard_policy
// fails the plan on that one instead.
locals {
  wildcard_in_use = var.refspec == "*" || var.workflow_ref == "*"

  # Each rule is the condition of a validation in variables.tf, and the two
  # must stay in step: a validation must name its own variable, so it can't
  # read these.
  wildcard_policy_rules = {
    refspec_shape                       = var.refspec == "*" || var.refspec == "pull_request" || var.refspec == "pull_request_target" || var.refspec == "version_tags" || startswith(var.refspec, "refs/")
    refspec_not_glob                    = var.refspec == "*" || !strcontains(var.refspec, "*")
    workflow_ref_shape                  = var.workflow_ref == "*" || startswith(var.workflow_ref, ".github/workflows/")
    workflow_ref_not_glob_or_ref_pinned = var.workflow_ref == "*" || (!strcontains(var.workflow_ref, "*") && !strcontains(var.workflow_ref, "@"))
    wildcard_justified                  = !local.wildcard_in_use || trimspace(var.wildcard_justification) != ""
    justification_not_stale             = local.wildcard_in_use || trimspace(var.wildcard_justification) == ""
    additional_federations_shape = alltrue([
      for federation in var.additional_federations : try(
        (contains(["pull_request", "pull_request_target", "version_tags"], federation.refspec) || startswith(federation.refspec, "refs/")) &&
        length(regexall("\\*", federation.refspec)) == 0 &&
        startswith(federation.workflow_ref, ".github/workflows/") &&
        length(regexall("\\*", federation.workflow_ref)) == 0,
        false
      )
    ])
    additional_workflow_refs_not_ref_pinned = !anytrue([for f in var.additional_federations : strcontains(f.workflow_ref, "@")])
  }

  # The names of the rules that hold, plus wildcard_in_use while a wildcard
  # is. A for expression with an unknown if clause is unknown as a whole, so
  # this stays unknown until every rule is known. ||, && and alltrue don't:
  # a known operand settles them without the others, as a known "*" refspec
  # settles wildcard_in_use while workflow_ref is unknown.
  wildcard_policy_holds = [
    for name, holds in merge(local.wildcard_policy_rules, { wildcard_in_use = local.wildcard_in_use }) : name if holds
  ]

  # Always empty, because the validations reject every rule it names; the
  # output is kept for callers that read it.
  wildcard_policy_violations = compact([
    local.wildcard_in_use && trimspace(var.wildcard_justification) == "" ? "unjustified-wildcard" : "",
    var.refspec != "*" && strcontains(var.refspec, "*") ? "glob-refspec" : "",
    var.workflow_ref != "*" && (strcontains(var.workflow_ref, "*") || strcontains(var.workflow_ref, "@")) ? "glob-or-ref-pinned-workflow_ref" : "",
    anytrue([for f in var.additional_federations : strcontains(f.workflow_ref, "@")]) ? "ref-pinned-additional-workflow_ref" : "",
    !local.wildcard_in_use && trimspace(var.wildcard_justification) != "" ? "stale-justification" : "",
  ])
}

// The binding depends on this resource, so it can't plan until every wildcard
// policy rule is known. The count reads them all: an input known only at apply
// makes it unknown, which fails the plan ("Invalid count argument") where the
// validation would wait for apply, after the grant was planned. And -target on
// the binding keeps the validations, which it would otherwise prune. The
// resource exists only while a wildcard is in use.
resource "terraform_data" "wildcard_policy" {
  count = contains(local.wildcard_policy_holds, "wildcard_in_use") ? 1 : 0
}
