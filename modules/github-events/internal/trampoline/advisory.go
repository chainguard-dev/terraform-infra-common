/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

package trampoline

import (
	"encoding/json"
	"errors"
	"fmt"
)

// repositoryAdvisoryEvent is the type of the event GitHub sends when a
// vulnerability is privately reported to a repository, and when the
// repository publishes an advisory.
const repositoryAdvisoryEvent = "repository_advisory"

// repositoryAdvisoryPayload is all of a repository_advisory payload that is
// forwarded. The rest holds the text of a vulnerability that may not be public
// yet and who reported it, which the broker would hand to every subscriber and
// recorder. A consumer reads the advisory from GitHub, with credentials that
// may see it.
type repositoryAdvisoryPayload struct {
	Action             string          `json:"action"`
	Repository         json.RawMessage `json:"repository,omitempty"`
	Organization       json.RawMessage `json:"organization,omitempty"`
	Installation       json.RawMessage `json:"installation,omitempty"`
	RepositoryAdvisory struct {
		GHSAID  string `json:"ghsa_id"`
		HTMLURL string `json:"html_url"`
	} `json:"repository_advisory"`
}

// redactRepositoryAdvisory is payload, a repository_advisory event's, with
// only the fields of repositoryAdvisoryPayload, and its advisory's URL. Its
// errors hold none of the payload.
func redactRepositoryAdvisory(payload []byte) (redacted []byte, url string, err error) {
	var p repositoryAdvisoryPayload
	if err := json.Unmarshal(payload, &p); err != nil {
		return nil, "", errors.New("the payload is not a repository advisory event")
	}
	if p.RepositoryAdvisory.GHSAID == "" || p.RepositoryAdvisory.HTMLURL == "" {
		return nil, "", errors.New("the payload names no advisory")
	}
	redacted, err = json.Marshal(p)
	if err != nil {
		return nil, "", fmt.Errorf("encoding the redacted payload: %w", err)
	}
	return redacted, p.RepositoryAdvisory.HTMLURL, nil
}
