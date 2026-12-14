/*
Copyright 2024 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

//go:generate go run ./

package main

import (
	"flag"
	"path/filepath"

	"github.com/chainguard-dev/clog"
	"github.com/chainguard-dev/terraform-infra-common/modules/github-events/internal/schemagen"
	"github.com/chainguard-dev/terraform-infra-common/modules/github-events/schemas"
)

var base = flag.String("base", "./../../schemas", "base directory to write to")

// outputs maps each committed schema file to the event it describes.
var outputs = []struct {
	file  string
	event any
}{
	{"pull_request.schema.json", schemas.Wrapper[schemas.PullRequestEvent]{}},
	{"workflow_run.schema.json", schemas.Wrapper[schemas.WorkflowRunEvent]{}},
	{"workflow_job.schema.json", schemas.Wrapper[schemas.WorkflowJobEvent]{}},
	{"issue_comment.schema.json", schemas.Wrapper[schemas.IssueCommentEvent]{}},
	{"issues.schema.json", schemas.Wrapper[schemas.IssueEvent]{}},
	{"push.schema.json", schemas.Wrapper[schemas.PushEvent]{}},
	{"check_run.schema.json", schemas.Wrapper[schemas.CheckRunEvent]{}},
	{"check_suite.schema.json", schemas.Wrapper[schemas.CheckSuiteEvent]{}},
	{"projects_v2_item.schema.json", schemas.Wrapper[schemas.ProjectsV2ItemEvent]{}},
	{"pull_request_review.schema.json", schemas.Wrapper[schemas.PullRequestReviewEvent]{}},
	{"pull_request_review_comment.schema.json", schemas.Wrapper[schemas.PullRequestReviewCommentEvent]{}},
}

func main() {
	flag.Parse()

	for _, o := range outputs {
		if err := schemagen.Generate(filepath.Join(*base, o.file), o.event); err != nil {
			clog.Fatalf("Failed to generate %T -> %s: %v", o.event, o.file, err)
		}
	}
}
