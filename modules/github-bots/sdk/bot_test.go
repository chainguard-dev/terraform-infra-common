/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package sdk

import (
	"testing"

	cloudevents "github.com/cloudevents/sdk-go/v2"
	"github.com/google/go-cmp/cmp"
)

// Test_eventContext_handlerValues checks what a handler can read from its
// context about the event that it handles.
func Test_eventContext_handlerValues(t *testing.T) {
	event := cloudevents.NewEvent()
	event.SetID("72d3162e-cc78-11e3-81ab-4c9367dc0958")
	event.SetType(string(PullRequestEvent))
	event.SetSource("github.example")
	event.SetSubject("example/repository")
	event.SetExtension("action", "edited")

	ctx := eventContext(t.Context(), event)

	// read is what a handler reads from its context.
	type read struct {
		ID, Type, Subject, Attributes, Action any
	}

	want := read{
		ID:         "72d3162e-cc78-11e3-81ab-4c9367dc0958",
		Type:       "dev.chainguard.github.pull_request",
		Subject:    "example/repository",
		Attributes: map[string]any{"action": "edited"},
		Action:     "edited",
	}
	got := read{
		ID:         ctx.Value(ContextKeyID),
		Type:       ctx.Value(ContextKeyType),
		Subject:    ctx.Value(ContextKeySubject),
		Attributes: ctx.Value(ContextKeyAttributes),
		Action:     AttributeFromContext(ctx, "action"),
	}
	if diff := cmp.Diff(want, got); diff != "" {
		t.Errorf("handler values mismatch (-want +got):\n%s", diff)
	}
}
