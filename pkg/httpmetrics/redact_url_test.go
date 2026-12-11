/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package httpmetrics

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/go-cmp/cmp"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/sdk/trace/tracetest"
	"go.opentelemetry.io/otel/trace"
)

func TestWrapTransport_RedactsSignedURLQueryValues(t *testing.T) {
	sr := tracetest.NewSpanRecorder()
	prevTP := otel.GetTracerProvider()
	otel.SetTracerProvider(sdktrace.NewTracerProvider(sdktrace.WithSpanProcessor(sr)))
	t.Cleanup(func() { otel.SetTracerProvider(prevTP) })

	var wireQuery string
	srv := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		wireQuery = r.URL.RawQuery
	}))
	t.Cleanup(srv.Close)

	// observed is what the server received and the URL attributes on the
	// client span that WrapTransport recorded for the request.
	type observed struct {
		WireQuery string
		URLAttrs  map[attribute.Key]string
	}

	tests := []struct {
		name      string
		query     string
		wantQuery string
	}{{
		name:      "AWS SigV4 presigned URL",
		query:     "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20261209%2Fauto%2Fs3%2Faws4_request&X-Amz-Date=20261209T120000Z&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404",
		wantQuery: "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=REDACTED&X-Amz-Date=20261209T120000Z&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Signature=REDACTED",
	}, {
		name:      "AWS SigV4 with a session token",
		query:     "X-Amz-Credential=ASIAIOSFODNN7EXAMPLE%2F20261209%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Security-Token=IQoJb3JpZ2luX2VjEXAMPLE&X-Amz-Signature=5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7",
		wantQuery: "X-Amz-Credential=REDACTED&X-Amz-Security-Token=REDACTED&X-Amz-Signature=REDACTED",
	}, {
		name:      "GCS V4 signed URL",
		query:     "X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=signer%40example-project.iam.gserviceaccount.com%2F20261209%2Fauto%2Fstorage%2Fgoog4_request&X-Goog-Date=20261209T120000Z&X-Goog-Expires=900&X-Goog-SignedHeaders=host&X-Goog-Signature=8e2c3b9f0a1d4e5f6a7b8c9d0e1f2a3b",
		wantQuery: "X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=REDACTED&X-Goog-Date=20261209T120000Z&X-Goog-Expires=900&X-Goog-SignedHeaders=host&X-Goog-Signature=REDACTED",
	}, {
		name:      "GCS V4 signed URL with lowercase keys",
		query:     "x-goog-algorithm=GOOG4-RSA-SHA256&x-goog-credential=signer%40example-project.iam.gserviceaccount.com%2F20261209%2Fauto%2Fstorage%2Fgoog4_request&x-goog-date=20261209T120000Z&x-goog-expires=900&x-goog-signedheaders=host&x-goog-signature=8e2c3b9f0a1d4e5f6a7b8c9d0e1f2a3b",
		wantQuery: "x-goog-algorithm=GOOG4-RSA-SHA256&x-goog-credential=REDACTED&x-goog-date=20261209T120000Z&x-goog-expires=900&x-goog-signedheaders=host&x-goog-signature=REDACTED",
	}, {
		name:      "Azure shared access signature",
		query:     "sv=2022-11-02&sr=b&se=2026-12-09T13%3A00%3A00Z&sp=r&sig=Zm9vYmFyYmF6cXV4EXAMPLE%3D",
		wantQuery: "sv=2022-11-02&sr=b&se=2026-12-09T13%3A00%3A00Z&sp=r&sig=REDACTED",
	}, {
		name:      "AWS SigV2 presigned URL",
		query:     "AWSAccessKeyId=AKIAIOSFODNN7EXAMPLE&Expires=1765285200&Signature=vjbyPxybdZaNmGa%2ByT272YEAiv4%3D",
		wantQuery: "AWSAccessKeyId=REDACTED&Expires=1765285200&Signature=REDACTED",
	}, {
		name:      "GCS V2 signed URL",
		query:     "GoogleAccessId=signer%40example-project.iam.gserviceaccount.com&Expires=1765285200&Signature=dGhpcyBpcyBub3QgYSBzaWduYXR1cmU%3D",
		wantQuery: "GoogleAccessId=REDACTED&Expires=1765285200&Signature=REDACTED",
	}, {
		name:      "percent-encoded key",
		query:     "X%2DAmz%2DSignature=aeeed9bbccd4d02e&page=2",
		wantQuery: "X%2DAmz%2DSignature=REDACTED&page=2",
	}, {
		name:      "repeated key",
		query:     "sig=first&sig=second",
		wantQuery: "sig=REDACTED&sig=REDACTED",
	}, {
		name:      "key without a value",
		query:     "X-Amz-Signature&page=2",
		wantQuery: "X-Amz-Signature&page=2",
	}, {
		name:      "no signing parameters",
		query:     "page=2&per_page=100&q=a%20b",
		wantQuery: "page=2&per_page=100&q=a%20b",
	}}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			sr.Reset()
			wireQuery = ""

			req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, srv.URL+"/bucket/object?"+tt.query, nil)
			if err != nil {
				t.Fatalf("NewRequestWithContext: %v", err)
			}
			resp, err := (&http.Client{Transport: WrapTransport(http.DefaultTransport)}).Do(req)
			if err != nil {
				t.Fatalf("Do: %v", err)
			}
			_ = resp.Body.Close() // otelhttp ends the client span on body close

			var client sdktrace.ReadOnlySpan
			for _, s := range sr.Ended() {
				if s.SpanKind() == trace.SpanKindClient {
					client = s
					break
				}
			}
			if client == nil {
				t.Fatal("recorded client span: got none, want one")
			}

			got := observed{WireQuery: wireQuery, URLAttrs: map[attribute.Key]string{}}
			for _, kv := range client.Attributes() {
				if strings.HasPrefix(string(kv.Key), "url.") {
					got.URLAttrs[kv.Key] = kv.Value.String()
				}
			}
			want := observed{
				WireQuery: tt.query,
				URLAttrs: map[attribute.Key]string{
					"url.full": srv.URL + "/bucket/object?" + tt.wantQuery,
				},
			}
			if diff := cmp.Diff(want, got); diff != "" {
				t.Errorf("observed request (-want, +got):\n%s", diff)
			}
		})
	}
}
