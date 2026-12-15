/*
Copyright 2025 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package trampoline

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	cloudevents "github.com/cloudevents/sdk-go/v2"
	"github.com/cloudevents/sdk-go/v2/types"
	"github.com/google/go-cmp/cmp"
	"github.com/google/go-github/v88/github"
	"github.com/jonboulle/clockwork"
)

type fakeClient struct {
	cloudevents.Client

	events []cloudevents.Event
}

func (f *fakeClient) Send(_ context.Context, event cloudevents.Event) cloudevents.Result {
	fmt.Println("send!", event)
	f.events = append(f.events, event)
	return nil
}

func TestTrampoline(t *testing.T) {
	client := &fakeClient{}

	secret := []byte("hunter2")
	clock := clockwork.NewFakeClock()
	opts := ServerOptions{
		Secrets: [][]byte{
			[]byte("badsecret"), // This secret should be ignored
			secret,
		},
	}
	impl := NewServer(client, opts)
	impl.clock = clock

	srv := httptest.NewServer(impl)
	defer srv.Close()

	body := map[string]any{
		"action": "push",
		"repository": map[string]any{
			"full_name": "org/repo",
		},
		"foo": "bar",
	}
	resp, err := sendevent(t, srv.Client(), srv.URL, "push", body, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	// Generate expected event body
	b, err := json.Marshal(body)
	if err != nil {
		t.Fatalf("error encoding body: %v", err)
	}
	enc, err := json.Marshal(eventData{
		When: clock.Now(),
		Headers: &eventHeaders{
			HookID:                 "1234",
			DeliveryID:             "5678",
			UserAgent:              t.Name(),
			Event:                  "push",
			InstallationTargetType: "integration",
			InstallationTargetID:   "42",
		},
		Body: json.RawMessage(b),
	})
	if err != nil {
		t.Fatalf("error encoding body: %v", err)
	}

	want := []cloudevents.Event{{
		Context: cloudevents.EventContextV1{
			Type:            "dev.chainguard.github.push",
			Source:          *types.ParseURIRef("localhost"),
			ID:              "5678",
			DataContentType: cloudevents.StringOfApplicationJSON(),
			Subject:         new("org/repo"),
			Extensions: map[string]any{
				"action":     "push",
				"githubhook": "1234",
			},
		}.AsV1(),
		DataEncoded: enc,
	}}
	if diff := cmp.Diff(want, client.events); diff != "" {
		t.Error(diff)
	}
}

func sendevent(t *testing.T, client *http.Client, url string, eventType string, payload any, secret []byte) (*http.Response, error) {
	t.Helper()
	return sendeventFromHook(t, client, url, eventType, payload, secret, "1234")
}

// sendeventFromHook is sendevent with X-GitHub-Hook-ID set to hookID, or
// omitted when hookID is empty.
func sendeventFromHook(t *testing.T, client *http.Client, url string, eventType string, payload any, secret []byte, hookID string) (*http.Response, error) {
	t.Helper()

	b := new(bytes.Buffer)
	if err := json.NewEncoder(b).Encode(payload); err != nil {
		t.Fatalf("error encoding payload: %v", err)
	}

	// Compute the signature
	mac := hmac.New(sha256.New, secret)
	mac.Write(b.Bytes())
	sig := fmt.Sprintf("sha256=%s", hex.EncodeToString(mac.Sum(nil)))

	r, err := http.NewRequest(http.MethodPost, url, b)
	if err != nil {
		return nil, err
	}
	r.Host = "localhost"
	r.Header.Add("Content-Type", "application/json")
	r.Header.Add(github.SHA256SignatureHeader, sig)
	r.Header.Add(github.EventTypeHeader, eventType)
	if hookID != "" {
		r.Header.Add("X-Github-Hook-ID", hookID)
	}
	r.Header.Add(github.DeliveryIDHeader, "5678")
	r.Header.Add("X-GitHub-Hook-Installation-Target-Type", "integration")
	r.Header.Add("X-GitHub-Hook-Installation-Target-ID", "42")
	r.Header.Set("User-Agent", t.Name())

	return client.Do(r)
}

func TestForbidden(t *testing.T) {
	srv := httptest.NewServer(NewServer(&fakeClient{}, ServerOptions{}))
	defer srv.Close()

	// Doesn't really matter what we send, we just want to ensure we get a forbidden response
	resp, err := sendevent(t, srv.Client(), srv.URL, "push", nil, nil)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("unexpected status: %v", resp.Status)
	}
}

func TestWebhookIDFilter(t *testing.T) {
	secret := []byte("hunter2")
	opts := ServerOptions{
		Secrets:   [][]byte{secret},
		WebhookID: []string{"doesnotmatch"},
	}
	srv := httptest.NewServer(NewServer(&fakeClient{}, opts))
	defer srv.Close()

	// Send an event with the requested action
	resp, err := sendevent(t, srv.Client(), srv.URL, "check_run", nil, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusAccepted {
		t.Fatalf("unexpected status: %v", resp.Status)
	}
}

func TestRequestedOnlyWebhook(t *testing.T) {
	secret := []byte("hunter2")
	opts := ServerOptions{
		Secrets:              [][]byte{secret},
		RequestedOnlyWebhook: []string{"1234"},
	}
	srv := httptest.NewServer(NewServer(&fakeClient{}, opts))
	defer srv.Close()

	// Send an event with the requested action
	resp, err := sendevent(t, srv.Client(), srv.URL, "check_run", map[string]any{
		"action": "requested",
		"repository": map[string]any{
			"full_name": "org/repo",
		},
		"organization": map[string]any{
			"login": "org",
		},
	}, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	// Send the same event again, but without the requested action
	resp, err = sendevent(t, srv.Client(), srv.URL, "check_run", nil, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusAccepted {
		t.Fatalf("unexpected status: %v", resp.Status)
	}
}

func TestBoundSecrets(t *testing.T) {
	primary := []byte("hunter2")
	unbound := []byte("guardener")
	bound := []byte("codeowners-gate")
	const boundHook, otherHook = "690373031", "530976053"

	event := func(action string) map[string]any {
		return map[string]any{
			"action":       action,
			"repository":   map[string]any{"full_name": "org/repo"},
			"organization": map[string]any{"login": "org"},
		}
	}

	tests := []struct {
		name          string
		bound         []BoundSecret
		secret        []byte
		hookID        string
		eventType     string
		payload       any
		wantStatus    int
		wantForwarded bool
	}{{
		name:          "bound secret forwards a requested check_run from its hook",
		secret:        bound,
		hookID:        boundHook,
		eventType:     "check_run",
		payload:       event("requested"),
		wantStatus:    http.StatusOK,
		wantForwarded: true,
	}, {
		name:          "bound secret forwards a rerequested check_suite from its hook",
		secret:        bound,
		hookID:        boundHook,
		eventType:     "check_suite",
		payload:       event("rerequested"),
		wantStatus:    http.StatusOK,
		wantForwarded: true,
	}, {
		name:       "bound secret drops a completed check_run from its hook",
		secret:     bound,
		hookID:     boundHook,
		eventType:  "check_run",
		payload:    event("completed"),
		wantStatus: http.StatusAccepted,
	}, {
		name:       "bound secret drops a pull_request from its hook",
		secret:     bound,
		hookID:     boundHook,
		eventType:  "pull_request",
		payload:    event("opened"),
		wantStatus: http.StatusAccepted,
	}, {
		name:       "bound secret rejects a hook it is not bound to",
		secret:     bound,
		hookID:     otherHook,
		eventType:  "check_run",
		payload:    event("requested"),
		wantStatus: http.StatusForbidden,
	}, {
		name:       "bound secret rejects a delivery without a hook ID",
		secret:     bound,
		eventType:  "check_run",
		payload:    event("requested"),
		wantStatus: http.StatusForbidden,
	}, {
		name:       "bound secret with no hook IDs rejects every hook",
		bound:      []BoundSecret{{Secret: bound}},
		secret:     bound,
		hookID:     boundHook,
		eventType:  "check_run",
		payload:    event("requested"),
		wantStatus: http.StatusForbidden,
	}, {
		name: "bound secrets sharing a value accept each other's hooks",
		bound: []BoundSecret{
			{Secret: bound, HookIDs: []string{boundHook}},
			{Secret: bound, HookIDs: []string{otherHook}},
		},
		secret:        bound,
		hookID:        otherHook,
		eventType:     "check_run",
		payload:       event("requested"),
		wantStatus:    http.StatusOK,
		wantForwarded: true,
	}, {
		name:          "primary secret forwards a pull_request from the bound hook",
		secret:        primary,
		hookID:        boundHook,
		eventType:     "pull_request",
		payload:       event("opened"),
		wantStatus:    http.StatusOK,
		wantForwarded: true,
	}, {
		name:          "unbound additional secret forwards a pull_request from any hook",
		secret:        unbound,
		hookID:        otherHook,
		eventType:     "pull_request",
		payload:       event("opened"),
		wantStatus:    http.StatusOK,
		wantForwarded: true,
	}, {
		name:       "unknown secret is rejected",
		secret:     []byte("not-configured"),
		hookID:     boundHook,
		eventType:  "check_run",
		payload:    event("requested"),
		wantStatus: http.StatusForbidden,
	}}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			boundSecrets := tt.bound
			if boundSecrets == nil {
				boundSecrets = []BoundSecret{{Secret: bound, HookIDs: []string{boundHook}}}
			}
			client := &fakeClient{}
			srv := httptest.NewServer(NewServer(client, ServerOptions{
				Secrets:      [][]byte{primary, unbound},
				BoundSecrets: boundSecrets,
			}))
			defer srv.Close()

			resp, err := sendeventFromHook(t, srv.Client(), srv.URL, tt.eventType, tt.payload, tt.secret, tt.hookID)
			if err != nil {
				t.Fatalf("error sending event: %v", err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != tt.wantStatus {
				t.Errorf("status: got = %d, want = %d", resp.StatusCode, tt.wantStatus)
			}
			if got := len(client.events) > 0; got != tt.wantForwarded {
				t.Errorf("forwarded: got = %v, want = %v", got, tt.wantForwarded)
			}
		})
	}
}

func TestExtractPullRequestInfo(t *testing.T) {
	testCases := []struct {
		name      string
		eventType string
		payload   PayloadInfo
		expected  string
	}{{
		name:      "pull_request event with valid data",
		eventType: "pull_request",
		payload: PayloadInfo{
			PullRequest: pullRequestInfo{
				Number: 123,
			},
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
			},
		},
		expected: "foo/bar#123",
	}, {
		name:      "not a pull_request event",
		eventType: "push",
		payload: PayloadInfo{
			PullRequest: pullRequestInfo{
				Number: 123,
			},
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
			},
		},
		expected: "",
	}, {
		name:      "pull_request event with missing number",
		eventType: "pull_request",
		payload: PayloadInfo{
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
			},
		},
		expected: "",
	}, {
		name:      "pull_request event with missing repo",
		eventType: "pull_request",
		payload: PayloadInfo{
			PullRequest: pullRequestInfo{
				Number: 123,
			},
		},
		expected: "",
	}}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			// Call the function directly
			result := extractPullRequestInfo(tc.eventType, tc.payload)

			// Check the result
			if result != tc.expected {
				t.Errorf("result: got = %q, want = %q", result, tc.expected)
			}
		})
	}
}

func TestExtractPullRequestURL(t *testing.T) {
	testCases := []struct {
		name      string
		eventType string
		payload   PayloadInfo
		expected  string
	}{{
		name:      "pull_request event with valid data",
		eventType: "pull_request",
		payload: PayloadInfo{
			PullRequest: pullRequestInfo{
				Number: 123,
			},
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
				Owner: struct {
					Login string `json:"login,omitempty"`
				}{
					Login: "foo",
				},
				Name: "bar",
			},
		},
		expected: "https://github.com/foo/bar/pull/123",
	}, {
		name:      "not a pull_request event",
		eventType: "push",
		payload: PayloadInfo{
			Number: 123,
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
				Owner: struct {
					Login string `json:"login,omitempty"`
				}{
					Login: "foo",
				},
				Name: "bar",
			},
		},
		expected: "",
	}, {
		name:      "pull_request event with missing number",
		eventType: "pull_request",
		payload: PayloadInfo{
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
				Owner: struct {
					Login string `json:"login,omitempty"`
				}{
					Login: "foo",
				},
				Name: "bar",
			},
		},
		expected: "",
	}, {
		name:      "pull_request event with missing repo",
		eventType: "pull_request",
		payload: PayloadInfo{
			PullRequest: pullRequestInfo{
				Number: 123,
			},
		},
		expected: "",
	}}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			// Call the function directly
			result := extractPullRequestURL(tc.eventType, tc.payload)

			// Check the result
			if result != tc.expected {
				t.Errorf("result: got = %q, want = %q", result, tc.expected)
			}
		})
	}
}

func TestPullRequestExtension(t *testing.T) {
	client := &fakeClient{}
	secret := []byte("hunter2")
	clock := clockwork.NewFakeClock()
	opts := ServerOptions{
		Secrets:   [][]byte{secret},
		WebhookID: []string{"1234"},
	}
	impl := NewServer(client, opts)
	impl.clock = clock

	srv := httptest.NewServer(impl)
	defer srv.Close()

	// Send a pull_request event
	prPayload := map[string]any{
		"action": "opened",
		"pull_request": map[string]any{
			"number": 123,
		},
		"repository": map[string]any{
			"full_name": "foo/bar",
			"owner": map[string]any{
				"login": "foo",
			},
			"name": "bar",
		},
		"organization": map[string]any{
			"login": "foo",
		},
	}

	resp, err := sendevent(t, srv.Client(), srv.URL, "pull_request", prPayload, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	// Check that the pullrequest extension was added
	if len(client.events) != 1 {
		t.Fatalf("events: got = %d, want = 1", len(client.events))
	}

	// Check original pullrequest extension
	pullrequest, ok := client.events[0].Extensions()["pullrequest"]
	if !ok {
		t.Logf("Available extensions: %v", client.events[0].Extensions())
		t.Fatal("pullrequest extension not found")
	}
	if pullrequest != "foo/bar#123" {
		t.Errorf("pullrequest: got = %v, want = foo/bar#123", pullrequest)
	}

	// Check new pullrequesturl extension
	pullrequesturl, ok := client.events[0].Extensions()["pullrequesturl"]
	if !ok {
		t.Fatal("pullrequesturl extension not found")
	}
	if pullrequesturl != "https://github.com/foo/bar/pull/123" {
		t.Errorf("pullrequesturl: got = %v, want = https://github.com/foo/bar/pull/123", pullrequesturl)
	}

	// Reset client events
	client.events = nil

	// Send a non-pull_request event
	nonPrPayload := map[string]any{
		"action": "push",
		"repository": map[string]any{
			"full_name": "foo/bar",
		},
		"organization": map[string]any{
			"login": "foo",
		},
	}

	resp, err = sendevent(t, srv.Client(), srv.URL, "push", nonPrPayload, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	// Check that no pullrequest extension was added
	if len(client.events) != 1 {
		t.Fatalf("events: got = %d, want = 1", len(client.events))
	}

	// Check that neither pullrequest extension was added for non-PR events
	_, exists := client.events[0].Extensions()["pullrequest"]
	if exists {
		t.Fatal("pullrequest extension should not be present for non-PR events")
	}

	_, exists = client.events[0].Extensions()["pullrequesturl"]
	if exists {
		t.Fatal("pullrequesturl extension should not be present for non-PR events")
	}
}

func TestExtractHeadBranch(t *testing.T) {
	for _, tc := range []struct {
		name      string
		eventType string
		payload   string
		want      string
	}{{
		name:      "pull_request head ref",
		eventType: "pull_request",
		payload:   `{"pull_request":{"head":{"ref":"reconciler-a/path/foo"}}}`,
		want:      "reconciler-a/path/foo",
	}, {
		name:      "pull_request_review head ref",
		eventType: "pull_request_review",
		payload:   `{"pull_request":{"head":{"ref":"reconciler-b/widget/bash"}}}`,
		want:      "reconciler-b/widget/bash",
	}, {
		name:      "check_run PR head ref",
		eventType: "check_run",
		payload:   `{"check_run":{"check_suite":{"pull_requests":[{"head":{"ref":"reconciler-a/path/bar"}}]}}}`,
		want:      "reconciler-a/path/bar",
	}, {
		name:      "check_suite PR head ref",
		eventType: "check_suite",
		payload:   `{"check_suite":{"pull_requests":[{"head":{"ref":"reconciler-a/path/baz"}}]}}`,
		want:      "reconciler-a/path/baz",
	}, {
		name:      "check_suite not associated with a PR",
		eventType: "check_suite",
		payload:   `{"check_suite":{"pull_requests":[]}}`,
		want:      "",
	}, {
		name:      "non-PR event ignored",
		eventType: "push",
		payload:   `{"ref":"refs/heads/main"}`,
		want:      "",
	}, {
		name:      "pull_request without head",
		eventType: "pull_request",
		payload:   `{"pull_request":{"number":1}}`,
		want:      "",
	}} {
		t.Run(tc.name, func(t *testing.T) {
			var info PayloadInfo
			if err := json.Unmarshal([]byte(tc.payload), &info); err != nil {
				t.Fatalf("unmarshal payload: %v", err)
			}
			if got := extractHeadBranch(tc.eventType, info); got != tc.want {
				t.Errorf("extractHeadBranch() = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestExtractLabel(t *testing.T) {
	for _, tc := range []struct {
		name      string
		eventType string
		payload   string
		want      string
	}{{
		name:      "pull_request labeled",
		eventType: "pull_request",
		payload:   `{"action":"labeled","label":{"name":"request-review"},"pull_request":{"number":1}}`,
		want:      "request-review",
	}, {
		name:      "pull_request unlabeled",
		eventType: "pull_request",
		payload:   `{"action":"unlabeled","label":{"name":"request-review"},"pull_request":{"number":1}}`,
		want:      "request-review",
	}, {
		name:      "issues labeled",
		eventType: "issues",
		payload:   `{"action":"labeled","label":{"name":"bug"},"issue":{"number":2}}`,
		want:      "bug",
	}, {
		name:      "pull_request without label",
		eventType: "pull_request",
		payload:   `{"action":"opened","pull_request":{"number":1}}`,
		want:      "",
	}, {
		name:      "label definition event ignored",
		eventType: "label",
		payload:   `{"action":"created","label":{"name":"bug"}}`,
		want:      "",
	}} {
		t.Run(tc.name, func(t *testing.T) {
			var info PayloadInfo
			if err := json.Unmarshal([]byte(tc.payload), &info); err != nil {
				t.Fatalf("unmarshal payload: %v", err)
			}
			if got := extractLabel(tc.eventType, info); got != tc.want {
				t.Errorf("extractLabel() = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestLabelExtension(t *testing.T) {
	client := &fakeClient{}
	secret := []byte("hunter2")
	impl := NewServer(client, ServerOptions{
		Secrets:   [][]byte{secret},
		WebhookID: []string{"1234"},
	})
	impl.clock = clockwork.NewFakeClock()

	srv := httptest.NewServer(impl)
	defer srv.Close()

	payload := map[string]any{
		"action": "labeled",
		"label": map[string]any{
			"name": "request-review",
		},
		"pull_request": map[string]any{
			"number": 123,
		},
		"repository": map[string]any{
			"full_name": "foo/bar",
			"owner": map[string]any{
				"login": "foo",
			},
			"name": "bar",
		},
		"organization": map[string]any{
			"login": "foo",
		},
	}

	resp, err := sendevent(t, srv.Client(), srv.URL, "pull_request", payload, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}
	if len(client.events) != 1 {
		t.Fatalf("events: got = %d, want = 1", len(client.events))
	}
	if got, want := client.events[0].Extensions()["label"], "request-review"; got != want {
		t.Errorf("label extension: got = %v, want = %v", got, want)
	}
}

func TestExtractIssueURL(t *testing.T) {
	testCases := []struct {
		name      string
		eventType string
		payload   PayloadInfo
		expected  string
	}{{
		name:      "issues event with valid data",
		eventType: "issues",
		payload: PayloadInfo{
			Issue: struct {
				Number          int       `json:"number,omitempty"`
				PullRequestInfo *struct{} `json:"pull_request,omitempty"`
			}{
				Number: 456,
			},
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
				Owner: struct {
					Login string `json:"login,omitempty"`
				}{
					Login: "foo",
				},
				Name: "bar",
			},
		},
		expected: "https://github.com/foo/bar/issues/456",
	}, {
		name:      "issue_comment on issue (not PR)",
		eventType: "issue_comment",
		payload: PayloadInfo{
			Issue: struct {
				Number          int       `json:"number,omitempty"`
				PullRequestInfo *struct{} `json:"pull_request,omitempty"`
			}{
				Number:          789,
				PullRequestInfo: nil,
			},
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
				Owner: struct {
					Login string `json:"login,omitempty"`
				}{
					Login: "foo",
				},
				Name: "bar",
			},
		},
		expected: "https://github.com/foo/bar/issues/789",
	}, {
		name:      "issue_comment on PR (should not return issue URL)",
		eventType: "issue_comment",
		payload: PayloadInfo{
			Issue: struct {
				Number          int       `json:"number,omitempty"`
				PullRequestInfo *struct{} `json:"pull_request,omitempty"`
			}{
				Number:          789,
				PullRequestInfo: &struct{}{},
			},
			Repository: struct {
				FullName string `json:"full_name,omitempty"`
				Owner    struct {
					Login string `json:"login,omitempty"`
				} `json:"owner"`
				Name string `json:"name,omitempty"`
			}{
				FullName: "foo/bar",
				Owner: struct {
					Login string `json:"login,omitempty"`
				}{
					Login: "foo",
				},
				Name: "bar",
			},
		},
		expected: "",
	}}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			// Call the function directly
			result := extractIssueURL(tc.eventType, tc.payload)

			// Check the result
			if result != tc.expected {
				t.Errorf("result: got = %q, want = %q", result, tc.expected)
			}
		})
	}
}

func TestIssueURLExtension(t *testing.T) {
	client := &fakeClient{}
	secret := []byte("hunter2")
	clock := clockwork.NewFakeClock()
	opts := ServerOptions{
		Secrets: [][]byte{secret},
	}
	impl := NewServer(client, opts)
	impl.clock = clock

	srv := httptest.NewServer(impl)
	defer srv.Close()

	// Send an issues event
	issuePayload := map[string]any{
		"action": "opened",
		"issue": map[string]any{
			"number": 456,
		},
		"repository": map[string]any{
			"full_name": "foo/bar",
			"owner": map[string]any{
				"login": "foo",
			},
			"name": "bar",
		},
		"organization": map[string]any{
			"login": "foo",
		},
	}

	resp, err := sendevent(t, srv.Client(), srv.URL, "issues", issuePayload, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	// Check that the issueurl extension was added
	if len(client.events) != 1 {
		t.Fatalf("events: got = %d, want = 1", len(client.events))
	}

	issueurl, ok := client.events[0].Extensions()["issueurl"]
	if !ok {
		t.Logf("Available extensions: %v", client.events[0].Extensions())
		t.Fatal("issueurl extension not found")
	}
	if issueurl != "https://github.com/foo/bar/issues/456" {
		t.Errorf("issueurl: got = %v, want = https://github.com/foo/bar/issues/456", issueurl)
	}

	// Reset client events
	client.events = nil

	// Send an issue_comment event on an issue (not PR)
	issueCommentPayload := map[string]any{
		"action": "created",
		"issue": map[string]any{
			"number": 789,
			// No pull_request field means it's a regular issue
		},
		"comment": map[string]any{
			"id": 123,
		},
		"repository": map[string]any{
			"full_name": "foo/bar",
			"owner": map[string]any{
				"login": "foo",
			},
			"name": "bar",
		},
		"organization": map[string]any{
			"login": "foo",
		},
	}

	resp, err = sendevent(t, srv.Client(), srv.URL, "issue_comment", issueCommentPayload, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	// Check that the issueurl extension was added
	if len(client.events) != 1 {
		t.Fatalf("events: got = %d, want = 1", len(client.events))
	}

	issueurl, ok = client.events[0].Extensions()["issueurl"]
	if !ok {
		t.Fatal("issueurl extension not found for issue_comment")
	}
	if issueurl != "https://github.com/foo/bar/issues/789" {
		t.Errorf("issueurl: got = %v, want = https://github.com/foo/bar/issues/789", issueurl)
	}

	// Reset client events
	client.events = nil

	// Send an issue_comment event on a PR (should NOT get issueurl)
	prCommentPayload := map[string]any{
		"action": "created",
		"issue": map[string]any{
			"number":       123,
			"pull_request": map[string]any{}, // This indicates it's a PR
		},
		"comment": map[string]any{
			"id": 456,
		},
		"repository": map[string]any{
			"full_name": "foo/bar",
			"owner": map[string]any{
				"login": "foo",
			},
			"name": "bar",
		},
		"organization": map[string]any{
			"login": "foo",
		},
	}

	resp, err = sendevent(t, srv.Client(), srv.URL, "issue_comment", prCommentPayload, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	// Check that the issueurl extension was NOT added (but pullrequesturl should be)
	if len(client.events) != 1 {
		t.Fatalf("events: got = %d, want = 1", len(client.events))
	}

	_, hasIssueURL := client.events[0].Extensions()["issueurl"]
	if hasIssueURL {
		t.Fatal("issueurl extension should not be present for PR comments")
	}

	// But it should have pullrequesturl
	pullrequesturl, ok := client.events[0].Extensions()["pullrequesturl"]
	if !ok {
		t.Fatal("pullrequesturl extension not found for PR comment")
	}
	if pullrequesturl != "https://github.com/foo/bar/pull/123" {
		t.Errorf("pullrequesturl: got = %v, want = https://github.com/foo/bar/pull/123", pullrequesturl)
	}
}

func TestPullRequestURLExtensionMultipleEventTypes(t *testing.T) {
	client := &fakeClient{}
	secret := []byte("hunter2")
	opts := ServerOptions{
		Secrets: [][]byte{secret},
	}
	impl := NewServer(client, opts)

	srv := httptest.NewServer(impl)
	defer srv.Close()

	testCases := []struct {
		name        string
		eventType   string
		payload     map[string]any
		expectedURL string
	}{{
		name:      "pull_request_review event",
		eventType: "pull_request_review",
		payload: map[string]any{
			"action": "submitted",
			"pull_request": map[string]any{
				"number": 456,
			},
			"review": map[string]any{
				"id": 789,
			},
			"repository": map[string]any{
				"full_name": "org/repo",
				"owner": map[string]any{
					"login": "org",
				},
				"name": "repo",
			},
		},
		expectedURL: "https://github.com/org/repo/pull/456",
	}, {
		name:      "pull_request_review_comment event",
		eventType: "pull_request_review_comment",
		payload: map[string]any{
			"action": "created",
			"pull_request": map[string]any{
				"number": 789,
			},
			"comment": map[string]any{
				"id": 123,
			},
			"repository": map[string]any{
				"full_name": "user/project",
				"owner": map[string]any{
					"login": "user",
				},
				"name": "project",
			},
		},
		expectedURL: "https://github.com/user/project/pull/789",
	}, {
		name:      "check_run event without PR",
		eventType: "check_run",
		payload: map[string]any{
			"action": "completed",
			"check_run": map[string]any{
				"id":            777,
				"pull_requests": []any{}, // Empty array
			},
			"repository": map[string]any{
				"full_name": "test/repo",
				"owner": map[string]any{
					"login": "test",
				},
				"name": "repo",
			},
		},
		expectedURL: "", // No URL expected
	}}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			// Reset client events
			client.events = nil

			resp, err := sendevent(t, srv.Client(), srv.URL, tc.eventType, tc.payload, secret)
			if err != nil {
				t.Fatalf("error sending event: %v", err)
			}
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("unexpected status: %v", resp.Status)
			}

			// Check the event was received
			if len(client.events) != 1 {
				t.Fatalf("events: got = %d, want = 1", len(client.events))
			}

			// Check pullrequesturl extension
			pullrequesturl, hasPRURL := client.events[0].Extensions()["pullrequesturl"]
			if tc.expectedURL != "" {
				if !hasPRURL {
					t.Fatalf("pullrequesturl extension not found for %s event", tc.eventType)
				}
				if pullrequesturl != tc.expectedURL {
					t.Errorf("pullrequesturl: got = %v, want = %v", pullrequesturl, tc.expectedURL)
				}
			} else if hasPRURL {
				t.Errorf("pullrequesturl extension should not be present for %s event without PR", tc.eventType)
			}
		})
	}
}

func TestIsPullRequestMerged(t *testing.T) {
	testCases := []struct {
		name      string
		eventType string
		payload   PayloadInfo
		expected  bool
	}{{
		name:      "merged pull request",
		eventType: "pull_request",
		payload: PayloadInfo{
			Action: "closed",
			PullRequest: pullRequestInfo{
				Merged: true,
			},
		},
		expected: true,
	}, {
		name:      "closed but not merged pull request",
		eventType: "pull_request",
		payload: PayloadInfo{
			Action: "closed",
			PullRequest: pullRequestInfo{
				Merged: false,
			},
		},
		expected: false,
	}, {
		name:      "open pull request",
		eventType: "pull_request",
		payload: PayloadInfo{
			Action: "opened",
			PullRequest: pullRequestInfo{
				Merged: false,
			},
		},
		expected: false,
	}, {
		name:      "not a pull request event",
		eventType: "push",
		payload: PayloadInfo{
			Action: "closed",
			PullRequest: pullRequestInfo{
				Merged: true,
			},
		},
		expected: false,
	}}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			// Call the function directly
			result := isPullRequestMerged(tc.eventType, tc.payload)

			// Check the result
			if result != tc.expected {
				t.Errorf("result: got = %v, want = %v", result, tc.expected)
			}
		})
	}
}

func TestOrgFilter(t *testing.T) {
	secret := []byte("hunter2")
	opts := ServerOptions{
		Secrets:   [][]byte{secret},
		OrgFilter: []string{"org"},
	}
	srv := httptest.NewServer(NewServer(&fakeClient{}, opts))
	defer srv.Close()

	// Send an event with the requested action
	resp, err := sendevent(t, srv.Client(), srv.URL, "pull_request", map[string]any{
		"action": "opened",
	}, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusAccepted {
		t.Fatalf("unexpected status: %v", resp.Status)
	}

	resp, err = sendevent(t, srv.Client(), srv.URL, "pull_request", map[string]any{
		"action": "opened",
		"repository": map[string]any{
			"full_name": "org/repo",
		},
		"organization": map[string]any{
			"login": "org",
		},
	}, secret)
	if err != nil {
		t.Fatalf("error sending event: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("unexpected status: %v", resp.Status)
	}
}

func TestExtractActorType(t *testing.T) {
	// comment is a payload fragment: whoever wrote a comment is reported
	// separately from whoever triggered the event.
	userComment := func(typ string) PayloadInfo {
		var info PayloadInfo
		info.Comment.User.Type = typ
		return info
	}
	sender := func(typ string) PayloadInfo {
		var info PayloadInfo
		info.Sender.Type = typ
		return info
	}
	both := func(commentType, senderType string) PayloadInfo {
		info := userComment(commentType)
		info.Sender.Type = senderType
		return info
	}

	tests := []struct {
		name string
		info PayloadInfo
		want string
	}{{
		name: "comment author is a bot",
		info: userComment("Bot"),
		want: "Bot",
	}, {
		name: "comment author wins over the sender",
		info: both("User", "Bot"),
		want: "User",
	}, {
		name: "sender is used when there is no comment",
		info: sender("Bot"),
		want: "Bot",
	}, {
		name: "neither is present",
		info: PayloadInfo{},
		want: "",
	}}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := extractActorType(tc.info); got != tc.want {
				t.Errorf("extractActorType: got = %q, want = %q", got, tc.want)
			}
		})
	}
}
