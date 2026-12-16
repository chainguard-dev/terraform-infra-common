variable "azure_app_name" {
  description = "The name to give the Azure AD Application."
  type        = string
}

variable "description" {
  description = "The description to give the Azure AD Application."
  default     = "OIDC for GitHub Actions"
  type        = string
}

variable "subject" {
  description = "The GitHub Actions subject the Azure AD Application trusts. It must be a branch subject, 'repo:<owner>/<repo>:ref:refs/heads/<branch>' (an Enterprise Managed User owner keeps its '_<shortcode>' suffix), or GitHub's immutable form 'repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/<branch>', which GitHub.com uses by default for repositories created, renamed or transferred after 2026-07-15. Every other subject is refused, including 'pull_request', environment and custom-template subjects, because a pull request's job can obtain those and the application holds Contributor on a resource group. A branch subject limits the ref, not the trigger: GitHub also issues the default branch's ref to pull_request_target, workflow_run, issue_comment and other base-branch events, so a workflow on that branch that runs pull request code or artifacts can still federate as the application."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^repo:[A-Za-z0-9-]+(_[A-Za-z0-9]+)?(@[0-9]+)?/[A-Za-z0-9._-]+(@[0-9]+)?:ref:refs/heads/[^:[:space:]]+$", var.subject))
    error_message = "The subject must be a branch subject, repo:<owner>/<repo>:ref:refs/heads/<branch> or repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/<branch>. A pull request's job can obtain the other subject forms."
  }
}

variable "resource_group_id" {
  description = "The resource group ID to give permissions to use for the Azure AD Application."
  type        = string
}

variable "subscription_id" {
  description = "The subscription ID to give permissions to use for the Azure AD Application."
  type        = string
}
