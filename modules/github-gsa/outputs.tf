output "email" {
  value = google_service_account.this.email
}

output "impersonation_members" {
  description = "The principals allowed to impersonate the service account, as bound on it: the workflows, refs and events it federates."
  value       = google_service_account_iam_binding.allow-impersonation.members
}

output "wildcard_policy_violations" {
  description = "Wildcard-policy rules this binding breaks (unjustified-wildcard, glob-refspec, glob-or-ref-pinned-workflow_ref, ref-pinned-additional-workflow_ref, stale-justification). Always empty: the variable validations reject each of these at plan."
  value       = local.wildcard_policy_violations
}
