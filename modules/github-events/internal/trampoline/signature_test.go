/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package trampoline

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha1" //nolint:gosec // The test signs with SHA-1 to prove it is refused.
	"crypto/sha256"
	"encoding/hex"
	"hash"
	"net/http"
	"testing"

	"github.com/google/go-github/v88/github"
)

func sign(newHash func() hash.Hash, secret, body []byte) string {
	mac := hmac.New(newHash, secret)
	mac.Write(body)
	return hex.EncodeToString(mac.Sum(nil))
}

func TestValidatePayloadSignatureHeaders(t *testing.T) {
	secret := []byte("hunter2")
	body := []byte(`{"action":"opened"}`)

	tests := []struct {
		name    string
		headers map[string]string
		wantErr bool
	}{{
		name:    "sha256 header",
		headers: map[string]string{github.SHA256SignatureHeader: "sha256=" + sign(sha256.New, secret, body)},
	}, {
		name:    "sha1 header only",
		headers: map[string]string{github.SHA1SignatureHeader: "sha1=" + sign(sha1.New, secret, body)},
		wantErr: true,
	}, {
		name:    "sha1 value in the sha256 header",
		headers: map[string]string{github.SHA256SignatureHeader: "sha1=" + sign(sha1.New, secret, body)},
		wantErr: true,
	}, {
		name: "both headers, sha256 valid",
		headers: map[string]string{
			github.SHA256SignatureHeader: "sha256=" + sign(sha256.New, secret, body),
			github.SHA1SignatureHeader:   "sha1=" + sign(sha1.New, secret, body),
		},
	}, {
		name:    "no signature",
		headers: map[string]string{},
		wantErr: true,
	}}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			r, err := http.NewRequest(http.MethodPost, "http://localhost", bytes.NewReader(body))
			if err != nil {
				t.Fatalf("NewRequest: %v", err)
			}
			r.Header.Set("Content-Type", "application/json")
			for k, v := range tt.headers {
				r.Header.Set(k, v)
			}

			_, _, err = ValidatePayload(r, [][]byte{secret}, nil)
			if gotErr := err != nil; gotErr != tt.wantErr {
				t.Errorf("ValidatePayload() error = %v, wantErr %v", err, tt.wantErr)
			}
		})
	}
}
