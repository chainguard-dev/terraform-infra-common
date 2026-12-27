/*
Copyright 2025 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package trampoline

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/chainguard-dev/clog"
	cloudevents "github.com/cloudevents/sdk-go/v2"
	"github.com/google/go-github/v88/github"
	"github.com/jonboulle/clockwork"
)

// PayloadInfo is a minimal struct for GitHub webhook payload information,
// containing only the fields we need to process for our needs of setting cloud event headers.
type PayloadInfo struct {
	Action     string `json:"action,omitempty"`
	Number     int    `json:"number,omitempty"`
	Repository struct {
		FullName string `json:"full_name,omitempty"`
		Owner    struct {
			Login string `json:"login,omitempty"`
		} `json:"owner"`
		Name string `json:"name,omitempty"`
	} `json:"repository"`
	Organization struct {
		Login string `json:"login,omitempty"`
	} `json:"organization"`
	PullRequest pullRequestInfo `json:"pull_request"`
	Issue       struct {
		Number          int       `json:"number,omitempty"`
		PullRequestInfo *struct{} `json:"pull_request,omitempty"`
	} `json:"issue"`
	CheckRun struct {
		CheckSuite checkSuiteInfo `json:"check_suite"`
	} `json:"check_run"`
	CheckSuite checkSuiteInfo `json:"check_suite"`
	Comment    struct {
		ID   int `json:"id,omitempty"`
		User struct {
			Type string `json:"type,omitempty"`
		} `json:"user"`
	} `json:"comment"`
	Review struct {
		ID int `json:"id,omitempty"`
	} `json:"review"`
	Sender struct {
		Type string `json:"type,omitempty"`
	} `json:"sender"`
	Label struct {
		Name string `json:"name,omitempty"`
	} `json:"label"`
}

// pullRequestInfo holds the pull_request fields the extractors use. Named (not
// anonymous) so it can be constructed in tests and grow fields without breaking
// every literal.
type pullRequestInfo struct {
	Number int  `json:"number,omitempty"`
	Merged bool `json:"merged,omitempty"`
	Head   struct {
		Ref string `json:"ref,omitempty"`
	} `json:"head"`
}

// prRef is a minimal pull-request reference as it appears in check_suite payloads.
type prRef struct {
	Number int `json:"number,omitempty"`
	Head   struct {
		Ref string `json:"ref,omitempty"`
	} `json:"head"`
}

// checkSuiteInfo holds the check_suite fields the extractors use. It appears
// both at the top level (check_suite events) and nested under check_run.
type checkSuiteInfo struct {
	PullRequests []prRef `json:"pull_requests,omitempty"`
}

type Server struct {
	client       cloudevents.Client
	secrets      [][]byte
	boundSecrets []BoundSecret
	clock        clockwork.Clock
	// webhookID is an optional config that will instruct the trampoline to only listen to events coming from a specific webhook.
	// If webhookID is empty, the trampoline will listen to all events.
	webhookID            []string
	requestedOnlyWebhook []string
	orgFilter            []string
}

// BoundSecret is a webhook secret that only the hooks in HookIDs may use. A
// delivery that validates only with bound secrets is accepted when one of them
// lists its X-GitHub-Hook-ID, and then only as a requested check event. A
// BoundSecret with no HookIDs accepts no deliveries.
type BoundSecret struct {
	Secret  []byte
	HookIDs []string
}

type ServerOptions struct {
	// Secrets validate deliveries from any hook.
	Secrets              [][]byte
	BoundSecrets         []BoundSecret
	WebhookID            []string
	RequestedOnlyWebhook []string
	OrgFilter            []string
}

func NewServer(client cloudevents.Client, opts ServerOptions) *Server {
	return &Server{
		client:               client,
		secrets:              opts.Secrets,
		boundSecrets:         opts.BoundSecrets,
		requestedOnlyWebhook: opts.RequestedOnlyWebhook,
		webhookID:            opts.WebhookID,
		orgFilter:            opts.OrgFilter,
		clock:                clockwork.NewRealClock(),
	}
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	log := clog.FromContext(ctx)

	// https://docs.github.com/en/webhooks/using-webhooks/validating-webhook-deliveries
	payload, bound, err := ValidatePayload(r, s.secrets, s.boundSecrets)
	if err != nil {
		log.Errorf("failed to verify webhook: %v", err)
		w.WriteHeader(http.StatusForbidden)
		fmt.Fprintf(w, "failed to verify webhook: %v", err)
		return
	}

	// https://docs.github.com/en/webhooks/webhook-events-and-payloads#delivery-headers
	t := github.WebHookType(r)
	if t == "" {
		log.Errorf("missing X-GitHub-Event header")
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	log = log.With("event-type", t)

	hookID := r.Header.Get("X-GitHub-Hook-ID")
	// If webhookID is set, only listen to events from the specified webhook.
	if len(s.webhookID) > 0 {
		found := slices.Contains(s.webhookID, hookID)
		if !found {
			log.Warnf("ignoring event from webhook due to webhook_id %q %q", hookID, github.DeliveryID(r))
			// Use 202 Accepted to as an ACK, but no action taken.
			w.WriteHeader(http.StatusAccepted)
			return
		}
	}
	log = log.With("hook-id", hookID)

	// Unmarshal payload to extract necessary information
	var info PayloadInfo
	if err := json.Unmarshal(payload, &info); err != nil {
		log.Warnf("failed to unmarshal payload, cloud event headers will not be set: %v", err)
	}

	// Deliveries from requestedOnlyWebhook, or validated only by a bound secret, pass only if the event is a requested event.
	var requested bool
	if t == "check_run" || t == "check_suite" {
		requested = info.Action == "requested" || info.Action == "rerequested" || info.Action == "requested_action"
	}
	if !requested && (bound || slices.Contains(s.requestedOnlyWebhook, hookID)) {
		log.Warnf("ignoring event from webhook due to non-requested event %q %q", hookID, github.DeliveryID(r))
		// Use 202 Accepted to as an ACK, but no action taken.
		w.WriteHeader(http.StatusAccepted)
		return
	}

	// Store original event type for extension extraction
	originalEventType := t
	t = "dev.chainguard.github." + t

	// Extract repository and organization information
	repoFullName := info.Repository.FullName
	orgLogin := info.Organization.Login

	log = log.With("action", info.Action, "repo", repoFullName)

	// Filter webhook at org level.
	if len(s.orgFilter) > 0 {
		found := slices.Contains(s.orgFilter, orgLogin)
		if !found {
			log.Warnf("ignoring event from repository %q due to non-matching org", repoFullName)
			w.WriteHeader(http.StatusAccepted)
			return
		}
	}

	var advisoryURL string
	if originalEventType == repositoryAdvisoryEvent {
		if payload, advisoryURL, err = redactRepositoryAdvisory(payload); err != nil {
			log.Errorf("refusing to forward an advisory event %q: %v", github.DeliveryID(r), err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
	}

	log.Debugf("forwarding event: %s", t)

	event := cloudevents.NewEvent()
	event.SetID(github.DeliveryID(r))
	event.SetType(t)
	event.SetSource(r.Host)
	event.SetSubject(repoFullName)
	event.SetExtension("action", info.Action)
	// Needs to be an extension to be a filterable attribute.
	// See https://github.com/chainguard-dev/terraform-infra-common/blob/main/pkg/pubsub/cloudevent.go
	if hookID != "" {
		// Cloud Event attribute spec only allows [a-z0-9] :(
		event.SetExtension("githubhook", hookID)
	}

	// Add pullrequest extension for pull request events (original format)
	if prInfo := extractPullRequestInfo(originalEventType, info); prInfo != "" {
		event.SetExtension("pullrequest", prInfo)
	}

	// Add pullrequest-url extension for PR-related events
	if prURL := extractPullRequestURL(originalEventType, info); prURL != "" {
		event.SetExtension("pullrequesturl", prURL)
	}

	// Add issue-url extension for issue-related events
	if issueURL := extractIssueURL(originalEventType, info); issueURL != "" {
		event.SetExtension("issueurl", issueURL)
	}

	// Add headbranch extension (the PR's head branch) for PR-related events, so
	// consumers can filter by branch prefix — e.g. a reconciler subscribing only
	// to PRs it opened, whose branches are named "<identity>/...".
	if headBranch := extractHeadBranch(originalEventType, info); headBranch != "" {
		event.SetExtension("headbranch", headBranch)
	}

	// Add actortype extension so consumers can skip events written by bots,
	// for example a bot's own comments.
	if actorType := extractActorType(info); actorType != "" {
		event.SetExtension("actortype", actorType)
	}

	// Add label extension (the label added or removed) for labeled and
	// unlabeled events, so consumers can subscribe to a single label rather
	// than every label change.
	if label := extractLabel(originalEventType, info); label != "" {
		event.SetExtension("label", label)
	}

	// Add merged extension for merged pull requests
	if merged := isPullRequestMerged(originalEventType, info); merged {
		event.SetExtension("merged", true)
	}

	// Log all cloud event extensions in debug mode
	extensions := event.Extensions()
	if len(extensions) > 0 {
		log.Debugf("cloud event extensions: %+v", extensions)
	}

	// Add advisoryurl extension for repository advisory events, whose forwarded
	// payload says little else. It is set after the extensions are logged, since
	// the advisory may be private.
	if advisoryURL != "" {
		event.SetExtension("advisoryurl", advisoryURL)
	}

	if err := event.SetData(cloudevents.ApplicationJSON, eventData{
		When: s.clock.Now(),
		Headers: &eventHeaders{
			HookID:                 r.Header.Get("X-GitHub-Hook-ID"),
			DeliveryID:             r.Header.Get("X-GitHub-Delivery"),
			UserAgent:              r.Header.Get("User-Agent"),
			Event:                  r.Header.Get("X-GitHub-Event"),
			InstallationTargetType: r.Header.Get("X-GitHub-Hook-Installation-Target-Type"),
			InstallationTargetID:   r.Header.Get("X-GitHub-Hook-Installation-Target-ID"),
		},
		Body: payload,
	}); err != nil {
		log.Errorf("failed to set data: %v", err)
		w.WriteHeader(http.StatusInternalServerError)
		return
	}

	const retryDelay = 10 * time.Millisecond
	const maxRetry = 3
	rctx := cloudevents.ContextWithRetriesExponentialBackoff(context.WithoutCancel(ctx), retryDelay, maxRetry)
	if ceresult := s.client.Send(rctx, event); cloudevents.IsUndelivered(ceresult) || cloudevents.IsNACK(ceresult) {
		log.Errorf("Failed to deliver event: %v", ceresult)
		w.WriteHeader(http.StatusInternalServerError)
	}
	log.Debugf("event forwarded")
}

type eventData struct {
	When time.Time `json:"when"`
	// See https://docs.github.com/en/webhooks/webhook-events-and-payloads#delivery-headers
	Headers *eventHeaders   `json:"headers,omitempty"`
	Body    json.RawMessage `json:"body"`
}

// Relevant headers for GitHub webhook events that we want to record.
// See https://docs.github.com/en/webhooks/webhook-events-and-payloads#delivery-headers
type eventHeaders struct {
	HookID     string `json:"hook_id,omitempty"`
	DeliveryID string `json:"delivery_id,omitempty"`
	UserAgent  string `json:"user_agent,omitempty"`
	Event      string `json:"event,omitempty"`

	// InstallationTargetType and InstallationTargetID are what the webhook
	// was created on: "integration" and a GitHub App's ID for an App's
	// webhook. Like every header here they are unsigned, since GitHub's
	// signature covers only the body, and the secret that validated the
	// delivery is not recorded, so anyone holding an accepted secret can set
	// them to any value. Treat them as a hint: never as identity, unless the
	// receiving hook's secret belongs to that App alone, and never as
	// authorization without checking them against a source the sender cannot
	// write.
	InstallationTargetType string `json:"installation_target_type,omitempty"`
	InstallationTargetID   string `json:"installation_target_id,omitempty"`
}

// extractPullRequestInfo extracts pull request information from GitHub payload
// Returns a formatted string in the format "org/repo#number" or empty string if not a PR event
func extractPullRequestInfo(eventType string, info PayloadInfo) string {
	// Only process pull_request events
	if eventType != "pull_request" {
		return ""
	}

	// Extract information from our typed struct
	if info.PullRequest.Number > 0 && info.Repository.FullName != "" {
		return fmt.Sprintf("%s#%d", info.Repository.FullName, info.PullRequest.Number)
	}

	return ""
}

// extractPullRequestURL extracts the pull request URL from GitHub events that pertain to a PR
func extractPullRequestURL(eventType string, info PayloadInfo) string {
	owner := info.Repository.Owner.Login
	repo := info.Repository.Name
	if owner == "" || repo == "" {
		return ""
	}

	var prNumber int
	switch eventType {
	case "pull_request":
		prNumber = info.PullRequest.Number
	case "pull_request_review":
		prNumber = info.PullRequest.Number
	case "pull_request_review_comment":
		prNumber = info.PullRequest.Number
	case "issue_comment":
		// Check if this is a PR comment (issue comments can be on PRs too)
		if info.Issue.PullRequestInfo != nil && info.Issue.Number > 0 {
			prNumber = info.Issue.Number
		}
	case "check_run":
		if len(info.CheckRun.CheckSuite.PullRequests) > 0 {
			prNumber = info.CheckRun.CheckSuite.PullRequests[0].Number
		}
	case "check_suite":
		if len(info.CheckSuite.PullRequests) > 0 {
			prNumber = info.CheckSuite.PullRequests[0].Number
		}
	}

	if prNumber > 0 {
		return fmt.Sprintf("https://github.com/%s/%s/pull/%d", owner, repo, prNumber)
	}
	return ""
}

// extractHeadBranch returns the head branch (source ref) of the PR associated
// with a PR-related event, or "" if none. Automation that opens PRs commonly
// names its branches "<identity>/...", so consumers can prefix-filter on this
// attribute to receive only the PRs a given tool opened. For check events it
// reads the associated PR's head ref — the same pull_requests[0] element
// extractPullRequestURL reads for the PR number — rather than
// check_suite.head_branch, which can be null for check suites not tied to a PR.
//
// Field sources in the GitHub webhook payloads:
//   - pull_request[_review[_comment]]: pull_request.head.ref
//     https://docs.github.com/en/webhooks/webhook-events-and-payloads#pull_request
//   - check_run: check_run.check_suite.pull_requests[0].head.ref
//     https://docs.github.com/en/webhooks/webhook-events-and-payloads#check_run
//   - check_suite: check_suite.pull_requests[0].head.ref
//     https://docs.github.com/en/webhooks/webhook-events-and-payloads#check_suite
func extractHeadBranch(eventType string, info PayloadInfo) string {
	switch eventType {
	case "pull_request", "pull_request_review", "pull_request_review_comment":
		return info.PullRequest.Head.Ref
	case "check_run":
		if len(info.CheckRun.CheckSuite.PullRequests) > 0 {
			return info.CheckRun.CheckSuite.PullRequests[0].Head.Ref
		}
	case "check_suite":
		if len(info.CheckSuite.PullRequests) > 0 {
			return info.CheckSuite.PullRequests[0].Head.Ref
		}
	}
	return ""
}

// extractActorType returns the account type GitHub reports for whoever wrote
// the comment, or for whoever triggered the event when there is no comment
// ("User", "Bot", and so on). It is empty when the payload names neither.
func extractActorType(info PayloadInfo) string {
	if t := info.Comment.User.Type; t != "" {
		return t
	}
	return info.Sender.Type
}

// extractLabel returns the name of the label a labeled or unlabeled
// pull_request or issues event adds or removes, or "" otherwise. GitHub
// delivers one event per label, so a consumer filtering on this attribute
// receives exactly the changes to the label it names.
//
// Field source in the GitHub webhook payloads:
//   - pull_request: label.name
//     https://docs.github.com/en/webhooks/webhook-events-and-payloads#pull_request
//   - issues: label.name
//     https://docs.github.com/en/webhooks/webhook-events-and-payloads#issues
func extractLabel(eventType string, info PayloadInfo) string {
	switch eventType {
	case "pull_request", "issues":
		return info.Label.Name
	}
	return ""
}

// extractIssueURL extracts the issue URL from GitHub events that pertain to an issue
func extractIssueURL(eventType string, info PayloadInfo) string {
	owner := info.Repository.Owner.Login
	repo := info.Repository.Name
	if owner == "" || repo == "" {
		return ""
	}

	var issueNumber int
	switch eventType {
	case "issues":
		issueNumber = info.Issue.Number
	case "issue_comment":
		// Only add issue URL if this is NOT a PR comment
		if info.Issue.PullRequestInfo == nil && info.Issue.Number > 0 {
			issueNumber = info.Issue.Number
		}
	}

	if issueNumber > 0 {
		return fmt.Sprintf("https://github.com/%s/%s/issues/%d", owner, repo, issueNumber)
	}
	return ""
}

// isPullRequestMerged checks if a pull request event is for a merged PR
// Returns true if the event is a pull_request with "closed" action and merged=true
func isPullRequestMerged(eventType string, info PayloadInfo) bool {
	// Only process pull_request events
	if eventType != "pull_request" {
		return false
	}

	// A merged PR will have action="closed" and merged=true
	return info.Action == "closed" && info.PullRequest.Merged
}

// ValidatePayload validates the payload of a webhook request for a given set of secrets.
// If any of the secrets are valid, the payload is returned with no error.
// A bound secret is valid only for the hooks it lists; bound reports that
// only bound secrets validated the payload.
func ValidatePayload(r *http.Request, secrets [][]byte, boundSecrets []BoundSecret) (payload []byte, bound bool, err error) {
	// Largely forked from github.ValidatePayload - we can't use this directly to avoid consuming the body.
	// GitHub signs every delivery with HMAC-SHA256, so the SHA-1 header is
	// never needed. go-github picks the hash from the signature's prefix, so
	// a "sha1=" value in this header would otherwise be checked with SHA-1.
	signature := r.Header.Get(github.SHA256SignatureHeader)
	if !strings.HasPrefix(signature, "sha256=") {
		return nil, false, fmt.Errorf("missing or malformed %s header", github.SHA256SignatureHeader)
	}
	contentType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil {
		return nil, false, err
	}

	body, err := io.ReadAll(r.Body)
	if err != nil {
		return nil, false, err
	}

	for _, secret := range secrets {
		payload, err := github.ValidatePayloadFromBody(contentType, bytes.NewBuffer(body), signature, secret)
		if err == nil {
			return payload, false, nil
		}
	}

	// The signature does not cover X-GitHub-Hook-ID, so a bound secret limits
	// which hooks its holder can claim, not which hook sent the delivery.
	hookID := r.Header.Get("X-GitHub-Hook-ID")
	var signedByBound bool
	for _, b := range boundSecrets {
		payload, err := github.ValidatePayloadFromBody(contentType, bytes.NewBuffer(body), signature, b.Secret)
		if err != nil {
			continue
		}
		if hookID != "" && slices.Contains(b.HookIDs, hookID) {
			return payload, true, nil
		}
		signedByBound = true
	}
	if signedByBound {
		return nil, false, fmt.Errorf("hook ID %q is not bound to the secret that signed the payload", hookID)
	}
	return nil, false, fmt.Errorf("failed to validate payload")
}
