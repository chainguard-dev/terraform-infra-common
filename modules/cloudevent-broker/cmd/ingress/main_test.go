/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package main

import (
	"context"
	"crypto/rand"
	"log/slog"
	"slices"
	"testing"

	"cloud.google.com/go/pubsub/v2"
	"cloud.google.com/go/pubsub/v2/apiv1/pubsubpb"
	"cloud.google.com/go/pubsub/v2/pstest"
	cloudevents "github.com/cloudevents/sdk-go/v2"
	"github.com/google/go-cmp/cmp"
	"google.golang.org/api/option"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"

	"github.com/chainguard-dev/clog"
)

// newTestClient returns a Pub/Sub client backed by an in-memory server.
func newTestClient(t *testing.T) (*pstest.Server, *pubsub.Client) {
	t.Helper()

	srv := pstest.NewServer()
	t.Cleanup(func() { srv.Close() })

	conn, err := grpc.NewClient(srv.Addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatalf("grpc.NewClient: %v", err)
	}
	t.Cleanup(func() { conn.Close() })

	client, err := pubsub.NewClient(t.Context(), "test-project", option.WithGRPCConn(conn))
	if err != nil {
		t.Fatalf("pubsub.NewClient: %v", err)
	}
	t.Cleanup(func() { client.Close() })

	return srv, client
}

// newTestPublisher returns an ordering-enabled publisher backed by an
// in-memory Pub/Sub server. The server starts with auto-responses off so the
// test controls each publish outcome via AddPublishResponse.
func newTestPublisher(t *testing.T) (*pstest.Server, *pubsub.Publisher) {
	t.Helper()

	srv, client := newTestClient(t)

	const topicName = "projects/test-project/topics/events"
	if _, err := client.TopicAdminClient.CreateTopic(t.Context(), &pubsubpb.Topic{Name: topicName}); err != nil {
		t.Fatalf("CreateTopic: %v", err)
	}

	topic := client.Publisher(topicName)
	topic.EnableMessageOrdering = true
	topic.PublishSettings.CountThreshold = 1
	t.Cleanup(topic.Stop)

	srv.SetAutoPublishResponse(false)

	return srv, topic
}

func baseEvent(t *testing.T) cloudevents.Event {
	t.Helper()

	event := cloudevents.NewEvent()
	event.SetID("id")
	event.SetSource("source")
	event.SetType("type")

	return event
}

func orderedEvent(t *testing.T, key string) cloudevents.Event {
	t.Helper()

	event := baseEvent(t)
	event.SetExtension("partitionkey", key)

	return event
}

// forwarded captures the parts of a published message that forward controls:
// the ordering key it derives from the event and the actor it stamps on.
type forwarded struct {
	OrderingKey string
	Actor       string
}

func published(srv *pstest.Server) []forwarded {
	msgs := srv.Messages()

	out := make([]forwarded, len(msgs))
	for i, m := range msgs {
		out[i] = forwarded{OrderingKey: m.OrderingKey, Actor: m.Attributes["ce-actor"]}
	}

	return out
}

// buildPublishers dedupes publishers by topic (an override pointing at the
// default reuses the default; two types sharing a topic share one publisher),
// and rejects an empty override topic name.
func TestBuildPublishers(t *testing.T) {
	_, client := newTestClient(t)

	t.Run("override equal to default reuses the default publisher", func(t *testing.T) {
		def, byType, all, err := buildPublishers(client, "shared", map[string]string{"t.default": "shared"})
		if err != nil {
			t.Fatalf("buildPublishers: %v", err)
		}
		if byType["t.default"] != def {
			t.Errorf("override pointing at the default topic: got a separate publisher, want the default")
		}
		if len(all) != 1 {
			t.Errorf("distinct publishers: got %d, want 1", len(all))
		}
	})

	t.Run("types sharing a topic share one publisher, distinct from default", func(t *testing.T) {
		def, byType, all, err := buildPublishers(client, "shared", map[string]string{"t.a": "ded", "t.b": "ded"})
		if err != nil {
			t.Fatalf("buildPublishers: %v", err)
		}
		if byType["t.a"] != byType["t.b"] {
			t.Errorf("types sharing a topic: got different publishers, want the same")
		}
		if byType["t.a"] == def {
			t.Errorf("dedicated publisher: got the default publisher, want a distinct one")
		}
		if len(all) != 2 {
			t.Errorf("distinct publishers (shared + ded): got %d, want 2", len(all))
		}
		// Every publisher must enable message ordering — the dedicated topics
		// carry partitionkey-derived ordering keys, and publishing an ordered
		// message without it fails at runtime.
		for _, p := range all {
			if !p.EnableMessageOrdering {
				t.Errorf("publisher %p: EnableMessageOrdering = false, want true", p)
			}
		}
	})

	t.Run("empty override topic name errors", func(t *testing.T) {
		if _, _, _, err := buildPublishers(client, "shared", map[string]string{"t.x": ""}); err == nil {
			t.Errorf("empty override topic: got nil error, want error")
		}
	})
}

// publisherForType routes an event to its type's dedicated publisher when one is
// configured and to the default publisher otherwise.
func TestPublisherForType(t *testing.T) {
	def := &pubsub.Publisher{}
	dedicated := &pubsub.Publisher{}

	byType := map[string]*pubsub.Publisher{"dev.chainguard.registry.pull.v1": dedicated}

	if got := publisherForType(byType, def, "dev.chainguard.registry.pull.v1"); got != dedicated {
		t.Errorf("routed type: got %p, want dedicated publisher %p", got, dedicated)
	}
	if got := publisherForType(byType, def, "dev.chainguard.registry.push.v1"); got != def {
		t.Errorf("unrouted type: got %p, want default publisher %p", got, def)
	}
	if got := publisherForType(map[string]*pubsub.Publisher{}, def, "anything"); got != def {
		t.Errorf("empty map: got %p, want default publisher %p", got, def)
	}
}

// A publish failure pauses the message's ordering key in the client, so every
// later message for that key fails until the key is resumed. forward must
// resume the key on failure: a second event sharing the key has to reach the
// topic once the transient error clears.
func TestForwardResumesOrderingKeyAfterFailure(t *testing.T) {
	srv, topic := newTestPublisher(t)

	srv.AddPublishResponse(&pubsubpb.PublishResponse{}, status.Error(codes.InvalidArgument, "boom"))

	event := orderedEvent(t, "key-1")

	if err := forward(t.Context(), topic, event, "actor@example.com"); err == nil {
		t.Fatal("forward: got nil, want error from injected publish failure")
	}

	srv.SetAutoPublishResponse(true)

	if err := forward(t.Context(), topic, event, "actor@example.com"); err != nil {
		t.Errorf("forward after resume: got %v, want nil", err)
	}

	want := []forwarded{{OrderingKey: "key-1", Actor: "actor@example.com"}}
	if diff := cmp.Diff(want, published(srv)); diff != "" {
		t.Errorf("published messages (-want +got):\n%s", diff)
	}
}

// A keyless event carries no ordering key, so the client never pauses publishing
// on its behalf and forward never resumes anything. A failed keyless publish
// must leave later keyless publishes free to reach the topic, which is what
// makes enabling message ordering on the publisher safe for unordered traffic.
func TestForwardKeylessNotPausedByFailure(t *testing.T) {
	srv, topic := newTestPublisher(t)

	srv.AddPublishResponse(&pubsubpb.PublishResponse{}, status.Error(codes.InvalidArgument, "boom"))

	event := baseEvent(t)

	if err := forward(t.Context(), topic, event, "actor@example.com"); err == nil {
		t.Fatal("forward: got nil, want error from injected publish failure")
	}

	srv.SetAutoPublishResponse(true)

	if err := forward(t.Context(), topic, event, "actor@example.com"); err != nil {
		t.Errorf("keyless forward after failure: got %v, want nil", err)
	}

	want := []forwarded{{OrderingKey: "", Actor: "actor@example.com"}}
	if diff := cmp.Diff(want, published(srv)); diff != "" {
		t.Errorf("published messages (-want +got):\n%s", diff)
	}
}

// forward stamps the authenticated caller as the ce-actor attribute. An event
// may already carry an actor extension, which FromCloudEventWithOrdering copies
// into ce-actor, so forward must overwrite it: a source cannot pass off another
// actor as its own.
func TestForwardOverwritesEventSuppliedActor(t *testing.T) {
	srv, topic := newTestPublisher(t)
	srv.SetAutoPublishResponse(true)

	event := baseEvent(t)
	event.SetExtension("actor", "attacker@evil.example")

	if err := forward(t.Context(), topic, event, "actor@example.com"); err != nil {
		t.Fatalf("forward: got %v, want nil", err)
	}

	want := []forwarded{{OrderingKey: "", Actor: "actor@example.com"}}
	if diff := cmp.Diff(want, published(srv)); diff != "" {
		t.Errorf("published messages (-want +got):\n%s", diff)
	}
}

// recorder keeps each record it handles, with any attributes added through
// With, so a test sees every field a log line carries, whatever its name.
type recorder struct {
	records *[]slog.Record
	attrs   []slog.Attr
}

func (h recorder) Enabled(context.Context, slog.Level) bool { return true }

func (h recorder) Handle(_ context.Context, r slog.Record) error {
	r = r.Clone()
	r.AddAttrs(h.attrs...)
	*h.records = append(*h.records, r)
	return nil
}

func (h recorder) WithAttrs(attrs []slog.Attr) slog.Handler {
	h.attrs = slices.Concat(h.attrs, attrs)
	return h
}

func (h recorder) WithGroup(string) slog.Handler { return h }

// loggedFields calls forward, which must fail, and returns the fields of the
// one record it logs, level and message included. Each field maps to all of
// its values, so a field logged twice shows up.
func loggedFields(t *testing.T, topic *pubsub.Publisher, event cloudevents.Event) map[string][]string {
	t.Helper()

	var records []slog.Record
	ctx := clog.WithLogger(t.Context(), clog.New(recorder{records: &records}))
	if err := forward(ctx, topic, event, "actor@example.com"); err == nil {
		t.Fatal("forward: got = nil, want = the failed publish's error")
	}
	if len(records) != 1 {
		t.Fatalf("log records: got = %d, want = 1", len(records))
	}

	r := records[0]
	fields := map[string][]string{"level": {r.Level.String()}, "msg": {r.Message}}
	r.Attrs(func(a slog.Attr) bool {
		fields[a.Key] = append(fields[a.Key], a.Value.String())
		return true
	})
	return fields
}

// A failed publish logs one record naming the event by its ID and type, with
// the publish error. The sender's source, subject, data and extensions can be
// sensitive, so none of them may reach the log.
func TestForwardFailureLogsOnlyIDAndType(t *testing.T) {
	srv, topic := newTestPublisher(t)

	failure := rand.Text()
	srv.AddPublishResponse(&pubsubpb.PublishResponse{}, status.Error(codes.InvalidArgument, failure))

	event := cloudevents.NewEvent()
	event.SetID(rand.Text())
	event.SetType(rand.Text())
	event.SetSource(rand.Text())
	event.SetSubject(rand.Text())
	event.SetExtension("extra", rand.Text())
	if err := event.SetData(cloudevents.ApplicationJSON, map[string]string{"field": rand.Text()}); err != nil {
		t.Fatalf("SetData: %v", err)
	}

	want := map[string][]string{
		"level": {"ERROR"},
		"msg":   {"failed to forward event"},
		"id":    {event.ID()},
		"type":  {event.Type()},
		// The error is the record's only free text. It must be the publish
		// error exactly, so no part of the event can ride along in any encoding.
		"error": {status.Error(codes.InvalidArgument, failure).Error()},
	}
	if diff := cmp.Diff(want, loggedFields(t, topic, event)); diff != "" {
		t.Errorf("log record fields (-want +got):\n%s", diff)
	}
}

// A paused publish's error quotes the ordering key, which forward takes from
// the event's partitionkey, so forward logs a fixed error in its place.
func TestForwardPausedKeyLogsNoPartitionKey(t *testing.T) {
	srv, topic := newTestPublisher(t)

	// A failed publish pauses its ordering key until something resumes it, so
	// forward's publish for the key fails in the client and never reaches the
	// server. A retryable code here would hang the server's Close at cleanup.
	key := rand.Text()
	srv.AddPublishResponse(&pubsubpb.PublishResponse{}, status.Error(codes.InvalidArgument, rand.Text()))
	if _, err := topic.Publish(t.Context(), &pubsub.Message{Data: []byte(rand.Text()), OrderingKey: key}).Get(t.Context()); err == nil {
		t.Fatal("Publish: got = nil, want = the injected failure")
	}

	event := orderedEvent(t, key)
	want := map[string][]string{
		"level": {"ERROR"},
		"msg":   {"failed to forward event"},
		"id":    {event.ID()},
		"type":  {event.Type()},
		"error": {errOrderingKeyPaused.Error()},
	}
	if diff := cmp.Diff(want, loggedFields(t, topic, event)); diff != "" {
		t.Errorf("log record fields (-want +got):\n%s", diff)
	}
}
