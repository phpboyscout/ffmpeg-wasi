package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os/exec"
	"strings"
	"testing"
)

const token = "test-token"

// fakeGitLab serves one project's issues and records what is raised.
type fakeGitLab struct {
	pages  [][]issue
	raised []map[string]string
	labels func(asked string) []string
	status int
}

func (f *fakeGitLab) start(t *testing.T) string {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.EscapedPath() != "/projects/group%2Fproject/issues" {
			t.Errorf("unexpected path %s", r.URL.EscapedPath())
		}
		if f.status != 0 {
			http.Error(w, "broken", f.status)
			return
		}
		// A public project answers a search with no token, but never one with a bad token.
		got := r.Header.Get("PRIVATE-TOKEN")
		if got != token && (got != "" || r.Method != http.MethodGet) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		if r.Method == http.MethodGet {
			if got := r.URL.Query().Get("state"); got != "all" {
				t.Errorf("searched state %q, want all, or a closed ticket would be raised again", got)
			}
			if q := r.URL.Query(); q.Get("in") != "title" || !strings.HasPrefix(q.Get("search"), "Upgrade the engine to FFmpeg ") {
				t.Errorf("searched %q in %q, want the ticket's title", q.Get("search"), q.Get("in"))
			}
			found := []issue{}
			page := 0
			if r.URL.Query().Get("page") == "2" {
				page = 1
			}
			if page < len(f.pages) {
				found = f.pages[page]
			}
			if page+1 < len(f.pages) {
				w.Header().Set("X-Next-Page", "2")
			}
			_ = json.NewEncoder(w).Encode(found)
			return
		}
		var body map[string]string
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Error(err)
		}
		f.raised = append(f.raised, body)
		labels := []string{body["labels"]}
		if f.labels != nil {
			labels = f.labels(body["labels"])
		}
		w.WriteHeader(http.StatusCreated)
		_ = json.NewEncoder(w).Encode(issue{Title: body["title"], WebURL: "https://example.test/1", Labels: labels})
	}))
	t.Cleanup(srv.Close)
	return srv.URL
}

func upstreamWith(t *testing.T, tags ...string) string {
	t.Helper()
	dir := t.TempDir()
	run := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.test", "-c", "tag.gpgSign=false", "-c", "commit.gpgSign=false"}, args...)...)
		cmd.Env = append(cmd.Environ(), "GIT_COMMITTER_DATE=2026-11-20T12:00:00Z")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, out)
		}
	}
	run("init", "--quiet")
	run("commit", "--quiet", "--allow-empty", "-m", "x")
	for _, tag := range tags {
		run("tag", "-a", tag, "-m", tag)
	}
	return "file://" + dir
}

func watch(t *testing.T, f *fakeGitLab, built, tok string, dryRun bool, tags ...string) (string, error) {
	t.Helper()
	var out strings.Builder
	err := run(t.Context(), config{
		built:    built,
		upstream: upstreamWith(t, tags...),
		tracker:  newTracker(f.start(t), "group/project", tok),
		dryRun:   dryRun,
	}, &out)
	return out.String(), err
}

func TestANewReleaseRaisesOneLabelledTicket(t *testing.T) {
	f := &fakeGitLab{}
	if _, err := watch(t, f, "n9.0.1", token, false, "n9.0.1", "n9.0.3", "n9.1", "n9.2-dev"); err != nil {
		t.Fatal(err)
	}
	if len(f.raised) != 1 {
		t.Fatalf("raised %d tickets, want 1", len(f.raised))
	}
	got := f.raised[0]
	if got["title"] != "Upgrade the engine to FFmpeg 9.1" || got["labels"] != "priority::high" {
		t.Errorf("raised %q labelled %q", got["title"], got["labels"])
	}
	for _, want := range []string{"2026-11-20", "`n9.1.0-N`", "n9.0.1"} {
		if !strings.Contains(got["description"], want) {
			t.Errorf("description lacks %q:\n%s", want, got["description"])
		}
	}
	if strings.Contains(got["description"], "%!") || strings.Contains(got["description"], "@") {
		t.Errorf("description has a format error or an at-mention:\n%s", got["description"])
	}
}

func TestEveryKindOfReleaseIsNoticed(t *testing.T) {
	for name, c := range map[string]struct {
		built string
		tags  []string
		want  string
	}{
		"a patch on our branch":      {"n9.1.0", []string{"n9.1", "n9.1.1"}, "9.1.1"},
		"a patch on a patched build": {"n9.1.1", []string{"n9.1", "n9.1.1", "n9.1.2"}, "9.1.2"},
		"patches compare as numbers": {"n9.1.9", []string{"n9.1.10", "n9.1.9"}, "9.1.10"},
		"a minor release":            {"n9.1.3", []string{"n9.1.3", "n9.2"}, "9.2"},
		"minors compare as numbers":  {"n9.2.0", []string{"n9.10", "n9.2"}, "9.10"},
		"a major release":            {"n9.1.0", []string{"n10.0", "n9.1"}, "10.0"},
		"the newest of several":      {"n9.0.1", []string{"n10.0.1", "n9.0.1", "n10.0", "n9.3"}, "10.0.1"},
	} {
		t.Run(name, func(t *testing.T) {
			f := &fakeGitLab{}
			if _, err := watch(t, f, c.built, token, false, c.tags...); err != nil {
				t.Fatal(err)
			}
			if len(f.raised) != 1 || f.raised[0]["title"] != "Upgrade the engine to FFmpeg "+c.want {
				t.Errorf("raised %v, want one ticket for %s", f.raised, c.want)
			}
		})
	}
}

func TestNothingIsRaised(t *testing.T) {
	title := "Upgrade the engine to FFmpeg 9.1"
	near := issue{Title: title + ".1", State: "opened"}
	for name, c := range map[string]struct {
		built string
		tags  []string
		pages [][]issue
	}{
		"two-part and three-part forms are one version": {"n9.1.0", []string{"n9.1"}, nil},
		"a dev point is not a release":                  {"n9.1.0", []string{"n9.1", "n9.2-dev"}, nil},
		"a patch on an older branch is not ahead":       {"n9.1.0", []string{"n9.0.10", "n9.1"}, nil},
		"a patch on an older major is not ahead":        {"n10.0.0", []string{"n10.0", "n9.1.4"}, nil},
		"a ticket whose title changed case covers it":   {"n9.0.1", []string{"n9.0.1", "n9.1"}, [][]issue{{{Title: strings.ToLower(title), State: "closed"}}}},
		"a ticket with spaces round it covers it":       {"n9.0.1", []string{"n9.0.1", "n9.1"}, [][]issue{{{Title: " " + title + " ", State: "closed"}}}},
		"an open ticket covers it":                      {"n9.0.1", []string{"n9.0.1", "n9.1"}, [][]issue{{{Title: title, State: "opened"}}}},
		"a closed ticket covers it":                     {"n9.0.1", []string{"n9.0.1", "n9.1"}, [][]issue{{{Title: title, State: "closed"}}}},
		"a ticket on a later page covers it":            {"n9.0.1", []string{"n9.0.1", "n9.1"}, [][]issue{{near}, {{Title: title, State: "opened"}}}},
	} {
		t.Run(name, func(t *testing.T) {
			f := &fakeGitLab{pages: c.pages}
			if _, err := watch(t, f, c.built, token, false, c.tags...); err != nil {
				t.Fatal(err)
			}
			if len(f.raised) != 0 {
				t.Errorf("raised %v", f.raised)
			}
		})
	}
}

func TestATicketForAnotherVersionDoesNotCoverThisOne(t *testing.T) {
	f := &fakeGitLab{pages: [][]issue{{{Title: "Upgrade the engine to FFmpeg 9.1.1"}}}}
	if _, err := watch(t, f, "n9.0.1", token, false, "n9.0.1", "n9.1"); err != nil {
		t.Fatal(err)
	}
	if len(f.raised) != 1 {
		t.Errorf("raised %d tickets, want 1", len(f.raised))
	}
}

func TestADryRunRaisesNothingAndNeedsNoToken(t *testing.T) {
	f := &fakeGitLab{}
	out, err := watch(t, f, "n9.0.1", "", true, "n9.0.1", "n9.1")
	if err != nil {
		t.Fatal(err)
	}
	if len(f.raised) != 0 || !strings.Contains(out, "Upgrade the engine to FFmpeg 9.1\n") {
		t.Errorf("raised %v, printed:\n%s", f.raised, out)
	}
}

func TestItFailsLoudly(t *testing.T) {
	for name, c := range map[string]struct {
		f     *fakeGitLab
		built string
		tok   string
		tags  []string
		want  string
	}{
		"no token, even when up to date":      {&fakeGitLab{}, "n9.1.0", "", []string{"n9.1"}, "REPORTER_TOKEN"},
		"a dead token, even when up to date":  {&fakeGitLab{}, "n9.1.0", "dead-token", []string{"n9.1"}, "401"},
		"GitLab is broken":                    {&fakeGitLab{status: http.StatusBadGateway}, "n9.1.0", token, []string{"n9.1"}, "502"},
		"upstream lacks the version we build": {&fakeGitLab{}, "n9.1.0", token, []string{"n9.0.1", "n9.2"}, "do not include n9.1.0"},
		"upstream lists no releases":          {&fakeGitLab{}, "n9.1.0", token, nil, "do not include n9.1.0"},
		"a version that is not a release":     {&fakeGitLab{}, "master", token, []string{"n9.1"}, "not an FFmpeg release"},
		"GitLab drops the label":              {&fakeGitLab{labels: func(string) []string { return nil }}, "n9.0.1", token, []string{"n9.0.1", "n9.1"}, "did not apply the label"},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := watch(t, c.f, c.built, c.tok, false, c.tags...)
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Errorf("got %v, want an error containing %q", err, c.want)
			}
		})
	}
	t.Run("upstream cannot be reached", func(t *testing.T) {
		c := config{built: "n9.1.0", upstream: "file://" + t.TempDir(), tracker: newTracker("http://unused.invalid", "p", token)}
		if err := run(t.Context(), c, &strings.Builder{}); err == nil {
			t.Error("no error")
		}
	})
}

func TestTheTokenDoesNotFollowARedirect(t *testing.T) {
	elsewhere := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		t.Errorf("followed the redirect, with token %q", r.Header.Get("PRIVATE-TOKEN"))
	}))
	defer elsewhere.Close()
	gitlab := httptest.NewServer(http.RedirectHandler(elsewhere.URL, http.StatusFound))
	defer gitlab.Close()

	if _, err := newTracker(gitlab.URL, "p", token).find(t.Context(), "x"); err == nil {
		t.Error("no error")
	}
}
