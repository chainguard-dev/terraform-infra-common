#!/usr/bin/env bash
# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Runs the module's suite, then tests the module through a temporary caller
# whose inputs come from terraform_data outputs, unknown at plan. A test file
# can't pass an unknown value into the module under test, and expect_failures
# can't name a child module's checks, so the suite alone can't cover these:
#
# - A malformed notification channel after a computed one must fail the
#   notification_channels validation at plan. A validation that returns
#   unknown at the first unknown entry would let it plan.
# - A computed service_name too long for the alert display names must plan,
#   then fail each alert policy's precondition at apply, before the policy is
#   written. A postcondition would report only after the mock wrote it.
#
# tf-module-tests runs it in place of `terraform test`.

set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

terraform test "$@" -json

work=$(mktemp -d)
trap 'rm -rf -- "${work}"' EXIT
mkdir "${work}/slo" "${work}/tests"
cp -- *.tf "${work}/slo/"
# Reuse the providers the suite's init installed.
if [[ -d .terraform/providers ]]; then
  mkdir "${work}/.terraform"
  cp -R -- .terraform/providers "${work}/.terraform/"
fi
if [[ -f .terraform.lock.hcl ]]; then
  cp -- .terraform.lock.hcl "${work}/"
fi

# mock_provider attaches only to a provider the root module requires; without
# this block the real google provider runs and looks for credentials.
cat > "${work}/main.tf" <<'EOF'
terraform {
  required_providers {
    google = {
      source = "hashicorp/google"
    }
  }
}

variable "second_channel" {
  type    = string
  default = "projects/fixture-project/notificationChannels/2"
}

variable "service_name" {
  type    = string
  default = "fixture-svc"
}

resource "terraform_data" "first_channel" {
  input = "projects/fixture-project/notificationChannels/1"
}

resource "terraform_data" "service_name" {
  input = var.service_name
}

module "slo" {
  source = "./slo"

  project_id            = "fixture-project"
  service_name          = terraform_data.service_name.output
  regions               = ["us-central1"]
  notification_channels = [terraform_data.first_channel.output, var.second_channel]
  slo = {
    enable          = true
    enable_alerting = true
    monitor_gclb    = true
  }
}
EOF

# A failed run skips the rest of its file, so each file ends with its one
# failing run.
cat > "${work}/tests/computed_channel.tftest.hcl" <<'EOF'
mock_provider "google" {}

run "computed_channel_before_a_valid_one_plans_cleanly" {
  command = plan
}

run "computed_channel_before_a_malformed_one_is_rejected" {
  command = plan

  variables {
    second_channel = "fixture"
  }
}
EOF

cat > "${work}/tests/computed_service_name.tftest.hcl" <<'EOF'
mock_provider "google" {}

run "computed_oversized_service_name_plans" {
  command = plan

  variables {
    service_name = format("%0520d", 0)
  }
}

run "computed_oversized_service_name_fails_before_the_policy_write" {
  command = apply

  variables {
    service_name = format("%0520d", 0)
  }
}
EOF

cd -- "${work}"
terraform init -backend=false -input=false > /dev/null
# The rejected cases fail by design, so the exit status says nothing; the
# per-run results below decide. One region, both rolling periods and GCLB
# monitoring make six alert policies, so six precondition failures.
terraform test -json > results.json || true
if ! jq -se '
  (map(select(.type == "test_run" and .test_run.progress == "complete"))
    | map({(.test_run.run): .test_run.status}) | add) as $status
  | [.[] | select(.type == "diagnostic"
      and .["@testrun"] == "computed_oversized_service_name_fails_before_the_policy_write")
    | .diagnostic.summary] as $name_errors
  | $status.computed_channel_before_a_valid_one_plans_cleanly == "pass"
  and $status.computed_channel_before_a_malformed_one_is_rejected == "error"
  and any(.[]; .type == "diagnostic"
    and .["@testrun"] == "computed_channel_before_a_malformed_one_is_rejected"
    and .diagnostic.summary == "Invalid value for variable"
    and any(.diagnostic.snippet.values[]?; .traversal == "var.notification_channels"))
  and $status.computed_oversized_service_name_plans == "pass"
  and $status.computed_oversized_service_name_fails_before_the_policy_write == "error"
  and ($name_errors | map(select(. == "Resource precondition failed")) | length) == 6
  and ($name_errors | all(. == "Resource precondition failed"))
' results.json > /dev/null; then
  echo "A computed input was not rejected where expected:" >&2
  cat results.json >&2
  exit 1
fi
