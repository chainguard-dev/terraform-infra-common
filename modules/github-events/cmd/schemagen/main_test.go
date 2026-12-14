/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package main

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/chainguard-dev/terraform-infra-common/modules/github-events/internal/schemagen"
	"github.com/google/go-cmp/cmp"
)

// The recorder tables take their columns from the committed files, so a struct change that
// isn't regenerated never reaches BigQuery.
func TestCommittedSchemasMatchStructs(t *testing.T) {
	dir := t.TempDir()
	for _, o := range outputs {
		t.Run(o.file, func(t *testing.T) {
			path := filepath.Join(dir, o.file)
			if err := schemagen.Generate(path, o.event); err != nil {
				t.Fatalf("Generate: %v", err)
			}
			want, err := os.ReadFile(path)
			if err != nil {
				t.Fatalf("reading generated schema: %v", err)
			}
			got, err := os.ReadFile(filepath.Join("..", "..", "schemas", o.file))
			if err != nil {
				t.Fatalf("reading committed schema: %v", err)
			}
			if diff := cmp.Diff(string(want), string(got)); diff != "" {
				t.Errorf("committed %s differs from the struct; run go generate ./cmd/schemagen (-want, +got):\n%s", o.file, diff)
			}
		})
	}
}
