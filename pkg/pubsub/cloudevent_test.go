/*
Copyright 2023 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package pubsub

import (
	"testing"
	"time"

	"cloud.google.com/go/pubsub/v2"
	cloudevents "github.com/cloudevents/sdk-go/v2"
	"github.com/google/go-cmp/cmp"
	"github.com/google/go-cmp/cmp/cmpopts"
)

func TestFromCloudEvent(t *testing.T) {
	now := time.Unix(123456789, 0)
	tests := []struct {
		name string
		in   cloudevents.Event
		out  *pubsub.Message
	}{{
		name: "simple empty payload",
		in: func() cloudevents.Event {
			event := cloudevents.NewEvent()
			event.SetID("id")
			event.SetSource("source")
			event.SetType("type")
			event.SetSubject("subject")
			event.SetTime(now)

			event.SetData(cloudevents.ApplicationJSON, map[string]any{})
			return event
		}(),
		out: &pubsub.Message{
			Attributes: map[string]string{
				"ce-id":          "id",
				"ce-source":      "source",
				"ce-specversion": "1.0",
				"ce-type":        "type",
				"ce-subject":     "subject",
				"ce-time":        "1973-11-29T21:33:09Z",
				"content-type":   "application/json",
			},
			Data: []byte("{}"),
		},
	}, {
		name: "non-empty payload",
		in: func() cloudevents.Event {
			event := cloudevents.NewEvent()
			event.SetID("id")
			event.SetSource("source")
			event.SetType("another-type")
			event.SetSubject("subject")
			event.SetTime(now)

			event.SetData(cloudevents.ApplicationJSON, map[string]any{
				"foo": "bar",
				"baz": 3,
			})
			return event
		}(),
		out: &pubsub.Message{
			Attributes: map[string]string{
				"ce-id":          "id",
				"ce-source":      "source",
				"ce-specversion": "1.0",
				"ce-type":        "another-type",
				"ce-subject":     "subject",
				"ce-time":        "1973-11-29T21:33:09Z",
				"content-type":   "application/json",
			},
			Data: []byte(`{"baz":3,"foo":"bar"}`),
		},
	}, {
		name: "with extensions",
		in: func() cloudevents.Event {
			event := cloudevents.NewEvent()
			event.SetID("id")
			event.SetSource("source")
			event.SetType("another-type")
			event.SetSubject("subject")
			event.SetTime(now)

			event.SetData(cloudevents.ApplicationJSON, map[string]any{})

			event.SetExtension("ext1", "value1")
			event.SetExtension("ext2", "value2")
			event.SetExtension("policyresults", "true")
			return event
		}(),
		out: &pubsub.Message{
			Attributes: map[string]string{
				"ce-id":            "id",
				"ce-source":        "source",
				"ce-specversion":   "1.0",
				"ce-type":          "another-type",
				"ce-subject":       "subject",
				"ce-time":          "1973-11-29T21:33:09Z",
				"ce-ext1":          "value1",
				"ce-ext2":          "value2",
				"ce-policyresults": "true",
				"content-type":     "application/json",
			},
			Data: []byte("{}"),
		},
	}, {
		name: "partitionkey extension does not set OrderingKey",
		in: func() cloudevents.Event {
			event := cloudevents.NewEvent()
			event.SetID("id")
			event.SetSource("source")
			event.SetType("type")
			event.SetSubject("subject")
			event.SetTime(now)
			event.SetData(cloudevents.ApplicationJSON, map[string]any{})
			event.SetExtension("partitionkey", "operations/abc123")
			return event
		}(),
		out: &pubsub.Message{
			Attributes: map[string]string{
				"ce-id":           "id",
				"ce-source":       "source",
				"ce-specversion":  "1.0",
				"ce-type":         "type",
				"ce-subject":      "subject",
				"ce-time":         "1973-11-29T21:33:09Z",
				"ce-partitionkey": "operations/abc123",
				"content-type":    "application/json",
			},
			Data: []byte("{}"),
		},
	}, {
		name: "extension with reserved name does not overwrite standard attribute",
		in: func() cloudevents.Event {
			event := cloudevents.NewEvent()
			event.SetID("real-id")
			event.SetSource("source")
			event.SetType("type")
			event.SetSubject("subject")
			event.SetTime(now)
			event.SetData(cloudevents.ApplicationJSON, map[string]any{})
			// "id" maps to "ce-id" which is a standard attribute.
			event.SetExtension("id", "evil-id")
			return event
		}(),
		out: &pubsub.Message{
			Attributes: map[string]string{
				"ce-id":          "real-id", // must NOT be overwritten by the extension
				"ce-source":      "source",
				"ce-specversion": "1.0",
				"ce-type":        "type",
				"ce-subject":     "subject",
				"ce-time":        "1973-11-29T21:33:09Z",
				"content-type":   "application/json",
			},
			Data: []byte("{}"),
		},
	}}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			out := FromCloudEvent(t.Context(), test.in)
			if diff := cmp.Diff(test.out, out, cmpopts.IgnoreUnexported(pubsub.Message{})); diff != "" {
				t.Errorf("(-want, +got): %s", diff)
			}
		})
	}
}

func TestFromCloudEventWithOrdering(t *testing.T) {
	now := time.Unix(123456789, 0)
	tests := []struct {
		name string
		in   cloudevents.Event
		out  *pubsub.Message
	}{{
		name: "partitionkey extension sets OrderingKey",
		in: func() cloudevents.Event {
			event := cloudevents.NewEvent()
			event.SetID("id")
			event.SetSource("source")
			event.SetType("type")
			event.SetSubject("subject")
			event.SetTime(now)
			event.SetData(cloudevents.ApplicationJSON, map[string]any{})
			event.SetExtension("partitionkey", "operations/abc123")
			return event
		}(),
		out: &pubsub.Message{
			Attributes: map[string]string{
				"ce-id":           "id",
				"ce-source":       "source",
				"ce-specversion":  "1.0",
				"ce-type":         "type",
				"ce-subject":      "subject",
				"ce-time":         "1973-11-29T21:33:09Z",
				"ce-partitionkey": "operations/abc123",
				"content-type":    "application/json",
			},
			Data:        []byte("{}"),
			OrderingKey: "operations/abc123",
		},
	}, {
		name: "no partitionkey leaves OrderingKey empty",
		in: func() cloudevents.Event {
			event := cloudevents.NewEvent()
			event.SetID("id")
			event.SetSource("source")
			event.SetType("type")
			event.SetSubject("subject")
			event.SetTime(now)
			event.SetData(cloudevents.ApplicationJSON, map[string]any{})
			return event
		}(),
		out: &pubsub.Message{
			Attributes: map[string]string{
				"ce-id":          "id",
				"ce-source":      "source",
				"ce-specversion": "1.0",
				"ce-type":        "type",
				"ce-subject":     "subject",
				"ce-time":        "1973-11-29T21:33:09Z",
				"content-type":   "application/json",
			},
			Data: []byte("{}"),
		},
	}}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			out := FromCloudEventWithOrdering(t.Context(), test.in)
			if diff := cmp.Diff(test.out, out, cmpopts.IgnoreUnexported(pubsub.Message{})); diff != "" {
				t.Errorf("(-want, +got): %s", diff)
			}
		})
	}
}

func TestFromIngressCloudEventReplacesActor(t *testing.T) {
	event := cloudevents.NewEvent()
	event.SetID("id")
	event.SetSource("source")
	event.SetType("type")
	event.SetTime(time.Unix(123456789, 0))
	event.SetExtension("actor", "forged@example.com")
	event.SetExtension("partitionkey", "key")
	event.SetData(cloudevents.ApplicationJSON, map[string]any{})

	out := FromIngressCloudEvent(t.Context(), event, "sender@example.com")
	if got, want := out.Attributes[ActorAttribute], "sender@example.com"; got != want {
		t.Errorf("%s: got = %q, want = %q", ActorAttribute, got, want)
	}
	if got, want := out.OrderingKey, "key"; got != want {
		t.Errorf("ordering key: got = %q, want = %q", got, want)
	}
}
