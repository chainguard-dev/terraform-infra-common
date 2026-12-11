/*
Copyright 2025 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package httpmetrics

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"maps"
	"net"
	"net/http"
	"net/http/httptrace"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/chainguard-dev/clog"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promauto"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"go.opentelemetry.io/otel/propagation"
)

const (
	CeTypeHeader          string = "ce-type"
	GoogClientTraceHeader string = "googclient_traceparent"
	OriginalTraceHeader   string = "original-traceparent"
)

// CacheResultHeader is how a response cache wrapped by this transport (that
// is, one between it and the network) says how it answered: "hit" for a
// replayed body GitHub confirmed with a 304, "changed" for a revalidation
// GitHub answered with a new body, "miss" for a request it had nothing
// cached for. Such a cache replays a 304 as the 200 it stands for, so this
// is the only way the github_api_call log can tell the two apart. The
// transport logs the value as the cache field and deletes the header, so
// callers above it never see it.
const CacheResultHeader = "X-Httpmetrics-Cache-Result"

// contextKey is an unexported type for context keys in this package, preventing
// collisions with keys defined in other packages.
type contextKey string

const (
	githubAppIDKey          contextKey = "github_app_id"
	githubInstallationIDKey contextKey = "github_installation_id"
)

// WithGitHubAppID returns a copy of ctx with the GitHub App ID attached.
// The transport reads this value to label rate limit metrics with the app
// that made the request, enabling per-app visibility into quota consumption.
func WithGitHubAppID(ctx context.Context, appID int64) context.Context {
	return context.WithValue(ctx, githubAppIDKey, strconv.FormatInt(appID, 10))
}

// WithGitHubInstallationID returns a copy of ctx with the GitHub installation
// ID attached. The transport reads this value to label rate limit metrics with
// the installation that made the request. GitHub enforces rate limits per
// installation, so this label identifies which (app, org) pair is consuming quota.
func WithGitHubInstallationID(ctx context.Context, installationID int64) context.Context {
	return context.WithValue(ctx, githubInstallationIDKey, strconv.FormatInt(installationID, 10))
}

var (
	mReqCount = promauto.NewCounterVec(
		prometheus.CounterOpts{
			Name: "http_client_request_count",
			Help: "The total number of HTTP requests",
		},
		[]string{"code", "method", "host", "service_name", "revision_name", "ce_type", "path"},
	)
	mReqInFlight = promauto.NewGaugeVec(
		prometheus.GaugeOpts{
			Name: "http_client_request_in_flight",
			Help: "The number of outgoing HTTP requests currently inflight",
		},
		[]string{"method", "host", "service_name", "revision_name", "ce_type", "path"},
	)
	mReqDuration = promauto.NewHistogramVec(
		prometheus.HistogramOpts{
			Name:    "http_client_request_duration_seconds",
			Help:    "The duration of HTTP requests",
			Buckets: []float64{.25, .5, 1, 2.5, 5, 10, 20, 30, 45, 60},
		},
		[]string{"code", "method", "host", "service_name", "revision_name", "ce_type", "path"},
	)
	seenHostMap = sync.Map{}
)

// bucketConfig holds the host-to-label mappings used by bucketize().
// Written once at startup via SetBuckets/SetBucketSuffixes, read on
// every HTTP round trip. Using atomic.Pointer avoids data races without
// adding mutex overhead on the hot path.
type bucketConfig struct {
	exact    map[string]string
	suffixes map[string]string
}

var activeBucketConfig atomic.Pointer[bucketConfig]

func init() {
	activeBucketConfig.Store(&bucketConfig{
		exact:    map[string]string{},
		suffixes: map[string]string{},
	})
}

// defaultBuckets maps well-known hosts to bucket labels even when the caller
// has not called SetBuckets. This is what lets OSS-derived services bundled
// into this package (e.g. octo-sts, which never calls SetBuckets) emit
// recognisable host labels — without it, every GitHub call would bucket as
// "other" and be invisible to dashboards filtering on `host=~"GH API|..."`.
//
// Labels deliberately match those in api-internal/pkg/metrics so dashboards
// see a single time series per host across the fleet.
var defaultBuckets = map[string]string{ //nolint:gosec // G101: constant name describes metric bucket, not a hardcoded secret
	"api.github.com":                       "GH API",
	"github.com":                           "GitHub",
	"ghcr.io":                              "GHCR",
	"pkg-containers.githubusercontent.com": "GHCR blob",
	"token.actions.githubusercontent.com":  "GitHub Actions Token",
}

// defaultBucketSuffixes maps well-known host suffixes to bucket labels for the
// same reason as defaultBuckets. Cloud Run services almost always talk to
// *.googleapis.com (Secret Manager, KMS, Firestore, GCS, etc.); without this,
// that traffic bucketed as "other" too.
var defaultBucketSuffixes = map[string]string{
	"googleapis.com": "Google API",
}

// SetBuckets configures exact host-to-label mappings. Must be called
// before the first HTTP request for the mappings to take effect.
func SetBuckets(b map[string]string) {
	cfg := *activeBucketConfig.Load()
	cfg.exact = b
	activeBucketConfig.Store(&cfg)
}

// SetBucketSuffixes configures suffix-based host-to-label mappings.
// Must be called before the first HTTP request for the mappings to take effect.
func SetBucketSuffixes(bs map[string]string) {
	cfg := *activeBucketConfig.Load()
	cfg.suffixes = bs
	activeBucketConfig.Store(&cfg)
}

// Transport is an http.RoundTripper that records metrics for each request.
var Transport = WrapTransport(http.DefaultTransport)

type MetricsTransport struct {
	http.RoundTripper

	inner http.RoundTripper
}

type metricsTransportOptions struct {
	skipBucketize bool
	propagate     bool
}

type TransportOption func(*metricsTransportOptions)

// WithSkipBucketize is a TransportOption that skips the bucketization of the host.
// This is useful for transports that talk to an unbounded number of hosts,
// where bucketization would cause excessive metric cardinality.
// If true, the host label will be set to "unbucketized".
func WithSkipBucketize(skip bool) TransportOption {
	return func(opts *metricsTransportOptions) {
		opts.skipBucketize = skip
	}
}

// WithTracePropagation controls whether outbound requests carry the caller's
// trace context. It defaults to true. When false, the client span is still
// recorded but no trace context is injected onto the outbound request.
func WithTracePropagation(propagate bool) TransportOption {
	return func(opts *metricsTransportOptions) {
		opts.propagate = propagate
	}
}

// noopPropagator injects nothing, so otelhttp records the client span but writes
// no trace context. Used when WithTracePropagation(false) is set.
var noopPropagator = propagation.NewCompositeTextMapPropagator()

// WrapTransport wraps an http.RoundTripper with instrumentation.
func WrapTransport(t http.RoundTripper, opts ...TransportOption) http.RoundTripper {
	topts := &metricsTransportOptions{propagate: true}
	for _, opt := range opts {
		opt(topts)
	}

	var otelOpts []otelhttp.Option
	if !topts.propagate {
		otelOpts = append(otelOpts, otelhttp.WithPropagators(noopPropagator))
	}

	return &MetricsTransport{
		RoundTripper: useGoogClientTraceparent(
			instrumentRequest(
				instrumentGitHubRateLimits(
					instrumentDockerHubRateLimit(
						otelhttp.NewTransport(
							redactSpanURL(newPreserveTraceparentTransport(t)),
							otelOpts...,
						),
					),
				), topts.skipBucketize,
			),
		),
		inner: t,
	}
}

// TransportUnwrapper is implemented by RoundTripper wrappers that can expose
// their underlying transport. This follows the same convention as errors.Unwrap.
type TransportUnwrapper interface {
	Unwrap() http.RoundTripper
}

// maxUnwrapDepth guards against infinite loops from buggy Unwrap implementations.
const maxUnwrapDepth = 10

// ExtractInnerTransport recursively unwraps layers of RoundTripper wrapping
// (MetricsTransport and any TransportUnwrapper) to find the base transport.
// Stops after maxUnwrapDepth iterations to prevent infinite loops.
func ExtractInnerTransport(rt http.RoundTripper) http.RoundTripper {
	for range maxUnwrapDepth {
		switch t := rt.(type) {
		case *MetricsTransport:
			rt = t.inner
		case TransportUnwrapper:
			rt = t.Unwrap()
		default:
			return rt
		}
	}
	return rt
}

func mapErrorToLabel(err error) string {
	msg := err.Error()
	if strings.Contains(msg, "no route to host") {
		return "no-route-to-host"
	}
	if strings.Contains(msg, "i/o timeout") {
		return "io-timeout"
	}
	if strings.Contains(msg, "TLS handshake timeout") {
		return "tls-handshake-timeout"
	}
	if strings.Contains(msg, "TLS handshake error") {
		return "tls-handshake-error"
	}
	if strings.Contains(msg, "unexpected EOF") {
		return "unexpected-eof"
	}
	return "unknown-error"
}

// These instrument methods based on promhttp, with bucketized host and Knative labels added:
// https://pkg.go.dev/github.com/prometheus/client_golang/prometheus/promhttp

func useGoogClientTraceparent(next http.RoundTripper) promhttp.RoundTripperFunc {
	return func(r *http.Request) (*http.Response, error) {
		restoreTraceparentHeader(r)
		return next.RoundTrip(r)
	}
}

func instrumentRequest(next http.RoundTripper, skipBucketize bool) promhttp.RoundTripperFunc {
	return func(r *http.Request) (*http.Response, error) {
		start := time.Now()

		host := bucketize(r.Context(), r.URL.Host, skipBucketize)

		path := ""
		if r.URL.Host == "api.github.com" {
			path = bucketizeGitHubPath(r.URL.Path)
		}

		baseLabels := prometheus.Labels{
			"method":        r.Method,
			"host":          host,
			"service_name":  serviceName,
			"revision_name": knativeRevisionName(),
			"ce_type":       r.Header.Get(CeTypeHeader),
			"path":          path,
		}

		g := mReqInFlight.With(baseLabels)
		g.Inc()
		defer g.Dec()

		labels := maps.Clone(baseLabels)
		resp, err := next.RoundTrip(r)
		if err == nil {
			labels["code"] = fmt.Sprintf("%d", resp.StatusCode)

			// We only record the duration if we got a response.
			mReqDuration.With(labels).Observe(time.Since(start).Seconds())
		} else {
			labels["code"] = mapErrorToLabel(err)
		}
		mReqCount.With(labels).Inc()

		return resp, err
	}
}

var setupWarning sync.Once

func bucketize(ctx context.Context, host string, skip bool) string {
	if skip {
		return "unbucketized"
	}

	cfg := activeBucketConfig.Load()

	// Caller-configured exact matches take precedence over package defaults so
	// services can override default labels if they want.
	if b, ok := cfg.exact[host]; ok {
		return b
	}
	// Then caller-configured suffix matches.
	for k, v := range cfg.suffixes {
		if strings.HasSuffix(host, "."+k) {
			return v
		}
	}
	// Fall back to package defaults for well-known hosts. See defaultBuckets.
	if b, ok := defaultBuckets[host]; ok {
		return b
	}
	for k, v := range defaultBucketSuffixes {
		if strings.HasSuffix(host, "."+k) {
			return v
		}
	}

	if len(cfg.exact) == 0 && len(cfg.suffixes) == 0 {
		setupWarning.Do(func() {
			clog.WarnContext(ctx, "no buckets configured, use httpmetrics.SetBuckets or SetBucketSuffixes")
		})
	} else {
		// Only log every 10th request to avoid flooding the logs.
		v, _ := seenHostMap.LoadOrStore(host, &atomic.Int64{})
		vInt := v.(*atomic.Int64)
		if seen := vInt.Add(1); (seen-1)%10 == 0 {
			clog.WarnContext(ctx, `bucketing host as "other", use httpmetrics.SetBucket{Suffixe}s`, "host", host, "seen", seen)
		}
	}

	return "other"
}

// rateLimitGaugeLabels label every github_rate_limit_* gauge. window is the
// minute of the hour the reporting budget resets at: one installation's
// calls can draw on more than one budget, each with its own reset time, and
// without the label those budgets overwrite one series and it alternates
// between their readings.
var rateLimitGaugeLabels = []string{"resource", "organization", "app_id", "installation_id", "window"}

var (
	mGitHubRateLimitRemaining = promauto.NewGaugeVec(
		prometheus.GaugeOpts{
			Name: "github_rate_limit_remaining",
			Help: "The number of requests remaining in the current rate limit window",
		},
		rateLimitGaugeLabels,
	)
	mGitHubRateLimit = promauto.NewGaugeVec(
		prometheus.GaugeOpts{
			Name: "github_rate_limit",
			Help: "The number of requests allowed during the rate limit window",
		},
		rateLimitGaugeLabels,
	)
	mGitHubRateLimitReset = promauto.NewGaugeVec(
		prometheus.GaugeOpts{
			Name: "github_rate_limit_reset",
			Help: "The timestamp at which the current rate limit window resets",
		},
		rateLimitGaugeLabels,
	)
	mGitHubRateLimitUsed = promauto.NewGaugeVec(
		prometheus.GaugeOpts{
			Name: "github_rate_limit_used",
			Help: "The fraction of the rate limit window used",
		},
		rateLimitGaugeLabels,
	)
	mGitHubRateLimitTimeToReset = promauto.NewGaugeVec(
		prometheus.GaugeOpts{
			Name: "github_rate_limit_time_to_reset",
			Help: "The number of minutes until the current rate limit window resets",
		},
		rateLimitGaugeLabels,
	)
	mGitHubRateLimitErrors = promauto.NewCounterVec(
		prometheus.CounterOpts{
			Name: "github_rate_limit_errors_total",
			Help: "GitHub API requests rejected by a primary or secondary rate limit",
		},
		[]string{"resource", "organization", "app_id", "installation_id", "service_name", "code", "rate_limit_type"},
	)
	mGitHubRetryAfterSeconds = promauto.NewHistogramVec(
		prometheus.HistogramOpts{
			Name:    "github_retry_after_seconds",
			Help:    "Retry-After values from GitHub rate limit responses",
			Buckets: []float64{1, 5, 15, 30, 60, 120, 300, 900, 1800, 3600},
		},
		[]string{"organization", "app_id", "installation_id", "service_name", "rate_limit_type"},
	)
)

// extractOrgFromGitHubURL extracts the organization from a GitHub API URL path.
// GitHub API URLs typically have the format: /repos/{org}/{repo}/... or /orgs/{org}/...
func extractOrgFromGitHubURL(path string) string {
	parts := strings.Split(strings.TrimPrefix(path, "/"), "/")
	if len(parts) < 2 {
		return "unknown"
	}

	// Handle /repos/{org}/{repo}/... URLs
	if parts[0] == "repos" && len(parts) >= 2 {
		return parts[1]
	}

	// Handle /orgs/{org}/... URLs
	if parts[0] == "orgs" && len(parts) >= 2 {
		return parts[1]
	}

	return "unknown"
}

// instrumentGitHubRateLimits is a promhttp.RoundTripperFunc that records GitHub rate limit metrics.
// See https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api?apiVersion=2022-11-28
func instrumentGitHubRateLimits(next http.RoundTripper) promhttp.RoundTripperFunc {
	return func(r *http.Request) (*http.Response, error) {
		start := time.Now()
		var conn remoteAddr
		if r.URL.Host == "api.github.com" {
			r = r.WithContext(httptrace.WithClientTrace(r.Context(), &httptrace.ClientTrace{GotConn: conn.record}))
		}
		resp, err := next.RoundTrip(r)
		var cacheResult string
		if resp != nil {
			cacheResult = resp.Header.Get(CacheResultHeader)
			resp.Header.Del(CacheResultHeader)
		}
		if err != nil {
			if r.URL.Host == "api.github.com" {
				clog.InfoContext(r.Context(), "github_api_call",
					"method", r.Method,
					"path_raw", r.URL.Path,
					"path_bucket", bucketizeGitHubPath(r.URL.Path),
					"error_label", mapErrorToLabel(err),
					"duration_ms", time.Since(start).Milliseconds(),
					"org", extractOrgFromGitHubURL(r.URL.Path),
					"remote_ip", conn.ip(),
					"ce_type", r.Header.Get(CeTypeHeader),
					"service_name", serviceName,
					"revision_name", knativeRevisionName(),
				)
			}
			return resp, err
		}
		if r.URL.Host == "api.github.com" {
			resource := resp.Header.Get("X-RateLimit-Resource")
			if resource == "" {
				resource = "unknown"
			}

			// Extract organization from the request URL
			organization := extractOrgFromGitHubURL(r.URL.Path)

			// Read caller-supplied app/installation IDs from the request context.
			// These are set by callers via WithGitHubAppID and WithGitHubInstallationID.
			// Empty string when not set — callers that do not set these values produce
			// time series with app_id="" and installation_id="".
			appID, _ := r.Context().Value(githubAppIDKey).(string)
			installationID, _ := r.Context().Value(githubInstallationIDKey).(string)

			val := func(key string) float64 {
				val := resp.Header.Get(key)
				if val == "" {
					return 0
				}
				i, err := strconv.Atoi(val)
				if err != nil {
					return 0
				}
				return float64(i)
			}
			reset := val("X-RateLimit-Reset")
			window := resetWindow(reset)
			labels := prometheus.Labels{
				"resource":        resource,
				"organization":    organization,
				"app_id":          appID,
				"installation_id": installationID,
				"window":          window,
			}
			gitHubRateLimitWindows.observe(labels, int64(reset), time.Now())

			remaining := val("X-RateLimit-Remaining")
			mGitHubRateLimitRemaining.With(labels).Set(remaining)

			limit := val("X-RateLimit-Limit")
			mGitHubRateLimit.With(labels).Set(limit)

			mGitHubRateLimitReset.With(labels).Set(reset)

			if limit > 0 {
				used := (limit - remaining) / limit
				mGitHubRateLimitUsed.With(labels).Set(used)
			}

			if reset > 0 {
				timeToReset := time.Until(time.Unix(int64(reset), 0)).Minutes()
				mGitHubRateLimitTimeToReset.With(labels).Set(timeToReset)
			}

			// Compute timeToReset only when the header is present.
			var timeToReset float64
			if reset > 0 {
				timeToReset = time.Until(time.Unix(int64(reset), 0)).Minutes()
			}

			// Proactive warning when approaching rate limit exhaustion (<10% remaining).
			// Only log at round-number boundaries to avoid flooding on every request.
			if limit > 0 && remaining > 0 && remaining/limit < 0.1 {
				rem := int64(remaining)
				if rem%1000 == 0 || (rem < 1000 && rem%100 == 0) {
					clog.WarnContextf(r.Context(), "GitHub rate limit <10%%: org=%s, resource=%s, remaining=%.0f/%.0f, reset_in=%.1fm",
						organization, resource, remaining, limit, timeToReset)
				}
			}

			// Count and log only genuine rate-limit rejections. A 403 that
			// classifyRateLimit does not recognise is a permission or policy
			// refusal and belongs to the caller's error handling, not here.
			if rateLimitType := classifyRateLimit(resp); rateLimitType != "" {
				mGitHubRateLimitErrors.With(prometheus.Labels{
					"resource":        resource,
					"organization":    organization,
					"app_id":          appID,
					"installation_id": installationID,
					"service_name":    serviceName,
					"code":            strconv.Itoa(resp.StatusCode),
					"rate_limit_type": rateLimitType,
				}).Inc()

				// Parse Retry-After header when present.
				if retryAfter := resp.Header.Get("Retry-After"); retryAfter != "" {
					if seconds, parseErr := strconv.Atoi(retryAfter); parseErr == nil {
						mGitHubRetryAfterSeconds.With(prometheus.Labels{
							"organization":    organization,
							"app_id":          appID,
							"installation_id": installationID,
							"service_name":    serviceName,
							"rate_limit_type": rateLimitType,
						}).Observe(float64(seconds))
					}
				}

				clog.WarnContextf(r.Context(), "GitHub rate limit hit: %s %s (org=%s, resource=%s, type=%s, remaining=%.0f, reset_in=%.1fm)",
					r.Method, r.URL.Path, organization, resource, rateLimitType, remaining, timeToReset)
			}

			// Emit one structured access log per GitHub API request so consumption
			// is queryable in Cloud Logging alongside the metrics emitted above.
			logAttrs := []any{
				"method", r.Method,
				"path_raw", r.URL.Path,
				"path_bucket", bucketizeGitHubPath(r.URL.Path),
				"status_code", resp.StatusCode,
				"duration_ms", time.Since(start).Milliseconds(),
				"org", organization,
				"app_id", appID,
				"installation_id", installationID,
				"rate_limit_resource", resource,
				"rate_limit_remaining", int64(remaining),
				"rate_limit_limit", int64(limit),
				"rate_limit_used", int64(val("X-RateLimit-Used")),
				"rate_limit_reset", int64(reset),
				"rate_limit_window", window,
				"remote_ip", conn.ip(),
				"ce_type", r.Header.Get(CeTypeHeader),
				"service_name", serviceName,
				"revision_name", knativeRevisionName(),
			}
			if cacheResult != "" {
				logAttrs = append(logAttrs, "cache", cacheResult)
			}
			if retryAfter := resp.Header.Get("Retry-After"); retryAfter != "" {
				if seconds, parseErr := strconv.Atoi(retryAfter); parseErr == nil {
					logAttrs = append(logAttrs, "retry_after_seconds", int64(seconds))
				}
			}
			clog.InfoContext(r.Context(), "github_api_call", logAttrs...)
		}
		return resp, err
	}
}

// remoteAddr records the IP address of the connection a request was sent on,
// from httptrace's GotConn. GitHub has been seen to answer one token's calls
// from more than one rate-limit budget; the address says whether the budget
// follows the server that answered.
type remoteAddr struct {
	addr atomic.Pointer[string]
}

func (a *remoteAddr) record(info httptrace.GotConnInfo) {
	if info.Conn == nil {
		return
	}
	if host, _, err := net.SplitHostPort(info.Conn.RemoteAddr().String()); err == nil {
		a.addr.Store(&host)
	}
}

// ip returns the recorded address, or "" when no connection was obtained.
func (a *remoteAddr) ip() string {
	if p := a.addr.Load(); p != nil {
		return *p
	}
	return ""
}

// resetWindow names the budget a response drew on by the minute of the hour
// it resets at, or "" when the response carried no reset time. A budget
// keeps its reset minute from window to window while it stays busy, so the
// minute identifies it across hours with at most 60 values.
func resetWindow(reset float64) string {
	if reset <= 0 {
		return ""
	}
	return strconv.Itoa(time.Unix(int64(reset), 0).UTC().Minute())
}

// gitHubRateLimitGauges are the gauges labelled by rateLimitGaugeLabels.
var gitHubRateLimitGauges = []*prometheus.GaugeVec{
	mGitHubRateLimitRemaining,
	mGitHubRateLimit,
	mGitHubRateLimitReset,
	mGitHubRateLimitUsed,
	mGitHubRateLimitTimeToReset,
}

// rateLimitWindows deletes a window's gauge series once its budget has
// reset. A gauge holds its last value, so a budget that stops being drawn on
// would otherwise keep reporting its final reading (95% used, say) for as
// long as the process lives, and keep any alert on it firing.
type rateLimitWindows struct {
	mu sync.Mutex
	// resets maps a series' labels other than window to the last reset time
	// each of its windows reported.
	resets map[string]map[string]int64
}

var gitHubRateLimitWindows = &rateLimitWindows{resets: make(map[string]map[string]int64)}

// observe records that labels' window resets at reset, and deletes the
// series of the same labels' other windows whose reset time has passed.
func (w *rateLimitWindows) observe(labels prometheus.Labels, reset int64, now time.Time) {
	key := strings.Join([]string{labels["resource"], labels["organization"], labels["app_id"], labels["installation_id"]}, "\x00")
	current := labels["window"]

	w.mu.Lock()
	defer w.mu.Unlock()
	windows, ok := w.resets[key]
	if !ok {
		windows = make(map[string]int64, 2)
		w.resets[key] = windows
	}
	windows[current] = reset
	for window, at := range windows {
		if window == current || at > now.Unix() {
			continue
		}
		stale := maps.Clone(labels)
		stale["window"] = window
		for _, g := range gitHubRateLimitGauges {
			g.Delete(stale)
		}
		delete(windows, window)
	}
}

// classifyRateLimit reports which GitHub rate limit rejected the response:
// "primary" when the response reports zero remaining quota, "secondary" when
// its body points at the secondary (abuse) rate-limit documentation, and ""
// for anything else. The rules are those of go-github's CheckResponse.
// GitHub attaches X-RateLimit-* headers to every authenticated response,
// permission refusals included, so the headers' presence says nothing about
// why a 403 was returned; only a zero remaining count does. The body is
// re-populated after reading so callers can still decode the error.
func classifyRateLimit(resp *http.Response) string {
	if resp.StatusCode != http.StatusForbidden && resp.StatusCode != http.StatusTooManyRequests {
		return ""
	}
	if resp.Header.Get("X-RateLimit-Remaining") == "0" {
		return "primary"
	}
	if resp.Body == nil {
		return ""
	}
	data, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	resp.Body = io.NopCloser(bytes.NewBuffer(data))
	if err != nil {
		return ""
	}
	if body := string(data); strings.Contains(body, "#abuse-rate-limits") || strings.Contains(body, "secondary-rate-limits") {
		return "secondary"
	}
	return ""
}

var (
	mDockerRateLimitRemaining = promauto.NewGauge(
		prometheus.GaugeOpts{
			Name: "docker_rate_limit_remaining",
			Help: "The number of requests remaining in the current rate limit window",
		},
	)
	mDockerRateLimit = promauto.NewGauge(
		prometheus.GaugeOpts{
			Name: "docker_rate_limit",
			Help: "The number of requests allowed during the rate limit window",
		},
	)
	mDockerRateLimitUsed = promauto.NewGauge(
		prometheus.GaugeOpts{
			Name: "docker_rate_limit_used",
			Help: "The fraction of the rate limit window used",
		},
	)
)

func instrumentDockerHubRateLimit(next http.RoundTripper) promhttp.RoundTripperFunc {
	return func(r *http.Request) (*http.Response, error) {
		resp, err := next.RoundTrip(r)
		if err != nil {
			return resp, err
		}
		if r.URL.Host == "index.docker.io" {
			// https://www.docker.com/blog/checking-your-current-docker-pull-rate-limits-and-status/
			// Values are like:
			// "Ratelimit-Limit: 100;w=21600" indicating "100 requests per 21600 seconds" (6 hours)
			// "Ratelimit-Remaining: 98;w=21600" indicating "98 requests remaining in the current 6 hour window"
			val := func(key string) float64 {
				val := resp.Header.Get(key)
				if val == "" {
					return 0
				}
				val, _, ok := strings.Cut(val, ";")
				if !ok {
					return 0
				}
				i, err := strconv.Atoi(val)
				if err != nil {
					return 0
				}
				return float64(i)
			}

			remaining := val("RateLimit-Remaining")
			if remaining > 0 {
				mDockerRateLimitRemaining.Set(remaining)
			}

			limit := val("RateLimit-Limit")

			if limit > 0 {
				mDockerRateLimit.Set(limit)
				used := (limit - remaining) / limit
				mDockerRateLimitUsed.Set(used)
			}
		}
		return resp, err
	}
}
