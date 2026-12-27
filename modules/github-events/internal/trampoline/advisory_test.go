/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package trampoline

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/go-cmp/cmp"
)

// TestRepositoryAdvisoryIsRedacted pins everything the broker is given of a
// private vulnerability report: which advisory, and where.
func TestRepositoryAdvisoryIsRedacted(t *testing.T) {
	const url = "https://github.com/org/repo/security/advisories/GHSA-aaaa-bbbb-cccc"
	client := &fakeClient{}
	secret := []byte("hunter2")
	srv := httptest.NewServer(NewServer(client, ServerOptions{Secrets: [][]byte{secret}}))
	defer srv.Close()

	repository := map[string]any{"full_name": "org/repo", "private": false}
	resp, err := sendevent(t, srv.Client(), srv.URL, "repository_advisory", map[string]any{
		"action":       "reported",
		"repository":   repository,
		"organization": map[string]any{"login": "org"},
		"installation": map[string]any{"id": 7},
		"sender":       map[string]any{"login": "SECRET-reporter", "type": "User"},
		"new_field":    "SECRET",
		"repository_advisory": map[string]any{
			"ghsa_id": "GHSA-aaaa-bbbb-cccc", "html_url": url,
			"summary": "SECRET", "description": "SECRET", "severity": "critical",
			"author":       map[string]any{"login": "SECRET-reporter"},
			"private_fork": map[string]any{"full_name": "org/SECRET"},
		},
	}, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK || len(client.events) != 1 {
		t.Fatalf("got status %v and %d events, want 200 and 1", resp.Status, len(client.events))
	}
	event := client.events[0]

	var data struct {
		Body map[string]any `json:"body"`
	}
	if err := json.Unmarshal(event.Data(), &data); err != nil {
		t.Fatal(err)
	}
	want := map[string]any{
		"action":              "reported",
		"repository":          repository,
		"organization":        map[string]any{"login": "org"},
		"installation":        map[string]any{"id": 7.0},
		"repository_advisory": map[string]any{"ghsa_id": "GHSA-aaaa-bbbb-cccc", "html_url": url},
	}
	if diff := cmp.Diff(want, data.Body); diff != "" {
		t.Errorf("forwarded body (-want, +got):\n%s", diff)
	}
	wantExtensions := map[string]any{"action": "reported", "githubhook": "1234", "actortype": "User", "advisoryurl": url}
	if diff := cmp.Diff(wantExtensions, event.Extensions()); diff != "" {
		t.Errorf("extensions (-want, +got):\n%s", diff)
	}
}

// An advisory event that cannot be redacted is refused, not forwarded whole.
func TestRepositoryAdvisoryNotForwardedWhole(t *testing.T) {
	for name, payload := range map[string]any{
		"no advisory":        map[string]any{"action": "reported", "description": "SECRET"},
		"advisory of a type": map[string]any{"action": "reported", "repository_advisory": "SECRET"},
		"not an object":      []string{"SECRET"},
		"no advisory URL": map[string]any{"action": "reported", "repository_advisory": map[string]any{
			"ghsa_id": "GHSA-aaaa-bbbb-cccc", "description": "SECRET",
		}},
		"no advisory ID": map[string]any{"action": "reported", "repository_advisory": map[string]any{
			"html_url": "https://github.com/org/repo/security/advisories/GHSA-aaaa-bbbb-cccc", "description": "SECRET",
		}},
	} {
		t.Run(name, func(t *testing.T) {
			client := &fakeClient{}
			secret := []byte("hunter2")
			srv := httptest.NewServer(NewServer(client, ServerOptions{Secrets: [][]byte{secret}}))
			defer srv.Close()
			resp, err := sendevent(t, srv.Client(), srv.URL, "repository_advisory", payload, secret)
			if err != nil {
				t.Fatalf("error sending event: %v", err)
			}
			if resp.StatusCode != http.StatusBadRequest || len(client.events) != 0 {
				t.Errorf("got status %v and %d events, want 400 and none", resp.Status, len(client.events))
			}
		})
	}
}
