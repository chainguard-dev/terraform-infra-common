# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# The application this module makes holds Contributor on a resource group, so
# only branch subjects are accepted: a pull request's job can obtain the
# pull_request, environment and custom-template forms.

mock_provider "azuread" {}
mock_provider "azurerm" {}

variables {
  azure_app_name    = "github-oidc-test-postsubmit"
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test"
  subscription_id   = "/subscriptions/00000000-0000-0000-0000-000000000000"
}

run "ref_subject_is_accepted" {
  command = plan

  variables {
    subject = "repo:chainguard-dev/example:ref:refs/heads/main"
  }

  assert {
    condition     = azuread_application_federated_identity_credential.this.subject == "repo:chainguard-dev/example:ref:refs/heads/main"
    error_message = "The federated credential must carry the subject it was given."
  }
}

run "immutable_id_subject_is_accepted" {
  command = plan

  variables {
    subject = "repo:octo-org@123456/octo-repo@456789:ref:refs/heads/main"
  }

  assert {
    condition     = azuread_application_federated_identity_credential.this.subject == "repo:octo-org@123456/octo-repo@456789:ref:refs/heads/main"
    error_message = "GitHub's owner and repository ID subject must reach the federated credential unchanged."
  }
}

run "managed_user_owner_subject_is_accepted" {
  command = plan

  variables {
    subject = "repo:mona-cat_octo/images:ref:refs/heads/main"
  }

  assert {
    condition     = azuread_application_federated_identity_credential.this.subject == "repo:mona-cat_octo/images:ref:refs/heads/main"
    error_message = "An Enterprise Managed User owner's _<shortcode> suffix must reach the federated credential unchanged."
  }
}

run "managed_user_immutable_id_subject_is_accepted" {
  command = plan

  variables {
    subject = "repo:mona-cat_octo@123456/images@456789:ref:refs/heads/main"
  }

  assert {
    condition     = azuread_application_federated_identity_credential.this.subject == "repo:mona-cat_octo@123456/images@456789:ref:refs/heads/main"
    error_message = "An Enterprise Managed User owner's immutable ID subject must reach the federated credential unchanged."
  }
}

run "managed_user_pull_request_subject_is_refused" {
  command = plan

  variables {
    subject = "repo:mona-cat_octo/images:pull_request"
  }

  expect_failures = [var.subject]
}

run "pull_request_subject_is_refused" {
  command = plan

  variables {
    subject = "repo:chainguard-dev/example:pull_request"
  }

  expect_failures = [var.subject]
}

run "repository_owner_template_subject_is_refused" {
  command = plan

  variables {
    subject = "repository_owner:chainguard-dev"
  }

  expect_failures = [var.subject]
}

run "environment_subject_is_refused" {
  command = plan

  variables {
    subject = "repo:chainguard-dev/example:environment:production"
  }

  expect_failures = [var.subject]
}

run "branch_subject_with_extra_claims_is_refused" {
  command = plan

  variables {
    subject = "repo:chainguard-dev/example:ref:refs/heads/main:job_workflow_ref:chainguard-dev/example/.github/workflows/x.yaml@refs/heads/main"
  }

  expect_failures = [var.subject]
}

run "empty_subject_is_refused" {
  command = plan

  variables {
    subject = ""
  }

  expect_failures = [var.subject]
}
