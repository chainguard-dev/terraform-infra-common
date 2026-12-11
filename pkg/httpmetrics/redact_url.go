/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package httpmetrics

import (
	"net/http"
	"net/url"
	"strings"

	"github.com/prometheus/client_golang/prometheus/promhttp"
	semconv "go.opentelemetry.io/otel/semconv/v1.43.0"
	"go.opentelemetry.io/otel/trace"
)

// sensitiveQueryKeys are the query parameters whose values are redacted from
// url.full. They include the keys that the OpenTelemetry semantic conventions
// for url.full list, and the credential and signature parameters of AWS
// Signature Version 2 and Cloud Storage signed URLs.
//
// The keys are in lower case and match case-insensitively, although the
// conventions match case-sensitively. Cloud Storage reads parameter names
// case-insensitively, and gsutil signurl writes them in lower case.
var sensitiveQueryKeys = map[string]struct{}{
	"awsaccesskeyid":       {},
	"googleaccessid":       {},
	"signature":            {},
	"x-amz-credential":     {},
	"x-amz-security-token": {},
	"x-amz-signature":      {},
	"x-goog-credential":    {},
	"x-goog-signature":     {},
	"sig":                  {},
}

// redactSpanURL replaces url.full on the span in the request's context with
// a copy of the URL in which the value of each sensitiveQueryKeys parameter
// is "REDACTED". It must run inside otelhttp.NewTransport: there the span is
// otelhttp's client span, which already has url.full, and the SDK keeps the
// last value set for an attribute. Outside it, the span would be the
// caller's.
//
// otelhttp redacts the semantic conventions' keys itself from v0.73.0, but
// only when a key is in its exact case and not percent-encoded. Keep this
// wrapper after upgrading: it also covers the other spellings and the keys
// that the conventions leave out.
func redactSpanURL(next http.RoundTripper) promhttp.RoundTripperFunc {
	return func(r *http.Request) (*http.Response, error) {
		if query, redacted := redactQuery(r.URL.RawQuery); redacted {
			u := *r.URL
			u.User = nil
			u.RawQuery = query
			trace.SpanFromContext(r.Context()).SetAttributes(semconv.URLFull(u.String()))
		}
		return next.RoundTrip(r)
	}
}

// redactQuery returns rawQuery with the value of each sensitiveQueryKeys
// parameter replaced by "REDACTED", and whether it replaced any. It leaves
// the keys, their encoding and the other parameters as they are.
func redactQuery(rawQuery string) (string, bool) {
	params := strings.Split(rawQuery, "&")
	redacted := false
	for i, param := range params {
		rawKey, _, hasValue := strings.Cut(param, "=")
		if !hasValue {
			continue
		}

		key, err := url.QueryUnescape(rawKey)
		if err != nil {
			key = rawKey
		}
		if _, ok := sensitiveQueryKeys[strings.ToLower(key)]; !ok {
			continue
		}

		params[i] = rawKey + "=REDACTED"
		redacted = true
	}
	return strings.Join(params, "&"), redacted
}
