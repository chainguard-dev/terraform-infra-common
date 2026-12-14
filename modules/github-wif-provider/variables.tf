variable "project_id" {
  type = string
}

variable "name" {
  description = "The name to give the provider pool."
  type        = string
}

variable "notification_channels" {
  description = "Deprecated: has no effect. No resource reads it. Retained so existing callers do not break. The refusal alert routes to refusal_alert.notification_channels."
  type        = list(string)
  default     = []
}

variable "github_org" {
  description = "The GitHub organizantion to grant access to. Eg: 'chainguard-dev'."
  type        = string
}

variable "github_org_id" {
  description = "Numeric ID of github_org (for example '123456789'). When set, the provider also requires assertion.repository_owner_id to match, so a different organization that later takes the github_org name is rejected. Empty skips the check."
  type        = string
  default     = ""
  validation {
    condition     = can(regex("^[0-9]*$", var.github_org_id))
    error_message = "github_org_id must be the numeric GitHub organization ID, or empty."
  }
}

variable "allowed_repositories" {
  description = "Repositories (\"<github_org>/<repo>\") whose tokens this pool accepts. List every repository that binds a service account in this pool. Empty keeps the org-wide condition."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for r in var.allowed_repositories : can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", r)) && startswith(r, "${var.github_org}/")])
    error_message = "Each allowed_repositories entry must be \"<github_org>/<repo>\"; the provider already rejects other orgs."
  }
}

variable "proposed_repositories" {
  description = "The allowed_repositories a pool is about to take, before it is applied. Creates a warning alert, routed like refusal_alert, when STS accepts a token from a repository on neither this list nor refused_repositories. Apply the list as allowed_repositories only after every check in the README's cutover checklist holds, including its inventory of the grants that name the pool: no matches alone is not enough, since missing or filtered audit entries also show none. Empty creates no alert. Requires refusal_alert, and ADMIN_READ Data Access audit logs on for sts.googleapis.com in project_id."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for r in var.proposed_repositories : can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", r)) && startswith(r, "${var.github_org}/")])
    error_message = "Each proposed_repositories entry must be \"<github_org>/<repo>\"; the provider already rejects other orgs."
  }
  validation {
    condition     = length(var.proposed_repositories) == 0 || var.refusal_alert != null
    error_message = "proposed_repositories needs refusal_alert: the pre-deny alert routes to its notification_channels and names its owner and terraform_root."
  }
}

variable "refused_repositories" {
  description = "Repositories (\"<github_org>/<repo>\") that exchange tokens in this pool but rely on nothing in it, which the operator has decided the allowlist will refuse. The pre-deny alert stops matching them, so its 24 hours with no matches can pass. They never join the allowlist."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for r in var.refused_repositories : can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", r)) && startswith(r, "${var.github_org}/")])
    error_message = "Each refused_repositories entry must be \"<github_org>/<repo>\"."
  }
  validation {
    condition     = length(setintersection(var.refused_repositories, var.proposed_repositories)) == 0 && length(setintersection(var.refused_repositories, var.allowed_repositories)) == 0
    error_message = "A repository can't be both refused and proposed or allowed."
  }
}

variable "refusal_alert" {
  description = "Creates an alert policy that fires when STS refuses a github_org repository's token at this provider's attribute_condition. notification_channels are full projects/PROJECT/notificationChannels/CHANNEL names. owner is who the alert's documentation says to escalate to, for example \"Infrastructure Engineering\". terraform_root is where the documentation says to fix allowed_repositories, for example \"chainguard-dev/mono env/dev-eco/iac/050-bootstrap-wif\". Null creates no alert. Set it whenever allowed_repositories or github_org_id is set: otherwise a repository missing from the list surfaces only as a failed CI job. The alert fires only when ADMIN_READ Data Access audit logs are on for sts.googleapis.com in project_id. Planning fails if owner and terraform_root are long enough that an alert's documentation would not fit in a Slack notification."
  type = object({
    notification_channels = list(string)
    owner                 = string
    terraform_root        = string
  })
  default = null

  validation {
    condition     = var.refusal_alert == null || try(length(var.refusal_alert.notification_channels) > 0 && alltrue([for c in var.refusal_alert.notification_channels : can(regex("^projects/[^/]+/notificationChannels/[^/]+$", c))]), false)
    error_message = "refusal_alert.notification_channels must list at least one full projects/PROJECT/notificationChannels/CHANNEL name."
  }

  validation {
    condition     = var.refusal_alert == null || try(trimspace(var.refusal_alert.owner) != "" && trimspace(var.refusal_alert.terraform_root) != "", false)
    error_message = "refusal_alert.owner must name who to escalate to, and refusal_alert.terraform_root where allowed_repositories is set."
  }
}
