#!/usr/bin/env bash
# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Plans the caller in main.tf once per wildcard policy input passed as an
# apply-time value, and expects each plan to fail on the module's
# terraform_data.wildcard_policy count. terraform test can't hold these cases:
# "Invalid count argument" is a plan error, not a checkable object that
# expect_failures can name. The "none" case, with every input known, must plan,
# so a fixture that fails for another reason fails this check too.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
module=$(cd -- "${here}/../.." && pwd)

# A copy, so init writes no lock file or .terraform directory into the tree.
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
mkdir -p "${work}/module/tests/plan_time_inputs"
cp "${module}"/*.tf "${work}/module/"
cp "${here}/main.tf" "${work}/module/tests/plan_time_inputs/"
root="${work}/module/tests/plan_time_inputs"
export TF_DATA_DIR="${work}/tfdata"
unset TF_WORKSPACE

terraform -chdir="${root}" init -backend=false -input=false -no-color > "${work}/init.log" 2>&1 || {
  cat "${work}/init.log"
  exit 1
}

# Planning needs no API call; send any to a closed port.
plan() {
  HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 NO_PROXY='' no_proxy='' \
    terraform -chdir="${root}" plan -input=false -lock=false -refresh=false -json \
    -var "apply_time=$1" > "${work}/$1.json" 2>&1
}

failed=0

if plan none; then
  echo "pass: none: every input known, the plan succeeds"
else
  echo "FAIL: none: the plan failed with every input known:"
  jq -r 'select(.type == "diagnostic") | .diagnostic | "  \(.severity): \(.summary): \(.detail)"' "${work}/none.json" || cat "${work}/none.json"
  failed=1
fi

for input in justification refspec workflow_ref stale_justification additional_refspec additional_workflow_ref; do
  if plan "${input}"; then
    echo "FAIL: ${input}: an apply-time ${input} planned; the policy decision was deferred to apply"
    failed=1
  elif jq -e -s 'any(.[]; .type == "diagnostic"
        and .diagnostic.summary == "Invalid count argument"
        and (.diagnostic.snippet.code | contains("count"))
        and (.diagnostic.snippet.context == "resource \"terraform_data\" \"wildcard_policy\""))' \
      "${work}/${input}.json" > /dev/null; then
    echo "pass: ${input}: an apply-time ${input} fails the plan on wildcard_policy's count"
  else
    echo "FAIL: ${input}: the plan failed, but not on wildcard_policy's count:"
    jq -r 'select(.type == "diagnostic") | .diagnostic | "  \(.severity): \(.summary): \(.detail)"' "${work}/${input}.json" || cat "${work}/${input}.json"
    failed=1
  fi
done

exit "${failed}"
