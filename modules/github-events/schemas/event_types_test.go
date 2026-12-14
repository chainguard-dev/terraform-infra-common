/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package schemas_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"cloud.google.com/go/bigquery"
	"github.com/chainguard-dev/terraform-infra-common/modules/github-events/schemas"
)

func decodeDraft[T any](pr func(T) schemas.PullRequest) func([]byte) (bigquery.NullBool, error) {
	return func(b []byte) (bigquery.NullBool, error) {
		var ev T
		if err := json.Unmarshal(b, &ev); err != nil {
			return bigquery.NullBool{}, err
		}
		return pr(ev).Draft, nil
	}
}

func fixture(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("..", "internal", "trampoline", "testdata", name))
	if err != nil {
		t.Fatalf("reading fixture: %v", err)
	}
	return b
}

func TestPullRequestDraft(t *testing.T) {
	pullRequest := decodeDraft(func(ev schemas.PullRequestEvent) schemas.PullRequest { return ev.PullRequest })
	review := decodeDraft(func(ev schemas.PullRequestReviewEvent) schemas.PullRequest { return ev.PullRequest })
	reviewComment := decodeDraft(func(ev schemas.PullRequestReviewCommentEvent) schemas.PullRequest { return ev.PullRequest })

	tests := []struct {
		name    string
		payload []byte
		decode  func([]byte) (bigquery.NullBool, error)
		want    bigquery.NullBool
	}{{
		name:    "pull_request opened, not a draft",
		payload: fixture(t, "pull_request_opened.json"),
		decode:  pullRequest,
		want:    bigquery.NullBool{Bool: false, Valid: true},
	}, {
		name:    "pull_request opened as a draft",
		payload: []byte(`{"action":"opened","pull_request":{"number":1,"draft":true}}`),
		decode:  pullRequest,
		want:    bigquery.NullBool{Bool: true, Valid: true},
	}, {
		name:    "pull_request without the flag",
		payload: []byte(`{"action":"opened","pull_request":{"number":1}}`),
		decode:  pullRequest,
		want:    bigquery.NullBool{},
	}, {
		name:    "pull_request_review submitted",
		payload: fixture(t, "pull_request_review_submitted.json"),
		decode:  review,
		want:    bigquery.NullBool{Bool: false, Valid: true},
	}, {
		name:    "pull_request_review_comment created",
		payload: fixture(t, "pull_request_review_comment_created.json"),
		decode:  reviewComment,
		want:    bigquery.NullBool{Bool: false, Valid: true},
	}}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := tt.decode(tt.payload)
			if err != nil {
				t.Fatalf("decode: %v", err)
			}
			if got != tt.want {
				t.Errorf("Draft: got = %+v, want = %+v", got, tt.want)
			}
		})
	}
}
