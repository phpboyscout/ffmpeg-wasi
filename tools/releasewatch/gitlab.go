package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strings"
)

type issue struct {
	Title  string   `json:"title"`
	State  string   `json:"state"`
	WebURL string   `json:"web_url"`
	Labels []string `json:"labels"`
}

// tracker is one GitLab project's issues.
type tracker struct {
	api, project, token string
	client              *http.Client
}

func newTracker(api, project, token string) *tracker {
	return &tracker{api: api, project: project, token: token, client: &http.Client{
		// Go forwards PRIVATE-TOKEN across hosts on a redirect.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
}

// find returns the issue with this title, open or closed, or nil. It ignores case and
// outer spaces, so a light edit to the title does not raise a second ticket.
func (t *tracker) find(ctx context.Context, title string) (*issue, error) {
	page := "1"
	for page != "" {
		q := url.Values{"state": {"all"}, "in": {"title"}, "search": {title}, "per_page": {"100"}, "page": {page}}
		var found []issue
		header, err := t.do(ctx, http.MethodGet, "?"+q.Encode(), nil, http.StatusOK, &found)
		if err != nil {
			return nil, fmt.Errorf("search issues: %w", err)
		}
		for _, i := range found {
			if strings.EqualFold(strings.TrimSpace(i.Title), title) {
				return &i, nil
			}
		}
		page = header.Get("X-Next-Page")
	}
	return nil, nil
}

func (t *tracker) create(ctx context.Context, title, description, label string) (*issue, error) {
	body := map[string]string{"title": title, "description": description, "labels": label}
	var made issue
	if _, err := t.do(ctx, http.MethodPost, "", body, http.StatusCreated, &made); err != nil {
		return nil, fmt.Errorf("create issue: %w", err)
	}
	// GitLab drops a label the account may not set, and still answers 201.
	if !slices.Contains(made.Labels, label) {
		return nil, fmt.Errorf("raised %s, but GitLab did not apply the label %s", made.WebURL, label)
	}
	return &made, nil
}

func (t *tracker) do(ctx context.Context, method, query string, body any, want int, into any) (http.Header, error) {
	var payload io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		payload = bytes.NewReader(b)
	}
	endpoint := t.api + "/projects/" + url.PathEscape(t.project) + "/issues" + query
	req, err := http.NewRequestWithContext(ctx, method, endpoint, payload)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	if t.token != "" {
		req.Header.Set("PRIVATE-TOKEN", t.token)
	}
	resp, err := t.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != want {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 500))
		return nil, fmt.Errorf("GitLab answered %s: %s", resp.Status, msg)
	}
	return resp.Header, json.NewDecoder(resp.Body).Decode(into)
}
