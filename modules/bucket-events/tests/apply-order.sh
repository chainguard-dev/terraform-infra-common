#!/usr/bin/env bash
# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Checks the order of a first apply. The grant that lets Pub/Sub invoke the
# trampoline must wait for the Cloud Run service, or it can fail because the
# service does not exist yet. The bucket notification must wait for the push
# subscription, or an event in between is not delivered. A test file sees
# values, not edges, so this reads the edges from `terraform graph`. Run it
# after `terraform init -backend=false` in the module.

set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

graph=$(terraform graph)

failures=0
need() {
  local from="$1" to="$2"
  if grep -qF "\"${from}\" -> \"${to}\"" <<<"${graph}"; then
    echo "ok   ${from} -> ${to}"
  else
    echo "FAIL ${from} must depend on ${to}"
    failures=$((failures + 1))
  fi
}

need module.authorize-delivery.google_cloud_run_v2_service_iam_member.authorize-calls \
  module.this.module.this.google_cloud_run_v2_service.this
need google_storage_notification.notification google_pubsub_subscription.this

if ((failures > 0)); then
  echo "${failures} apply-order check(s) failed: a first apply can fail or lose events"
  exit 1
fi
