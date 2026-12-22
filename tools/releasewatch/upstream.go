package main

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"
)

// upstreamTags lists the n* tags of the git repository at url.
func upstreamTags(ctx context.Context, url string) ([]string, error) {
	out, err := git(ctx, "ls-remote", "--tags", "--refs", url, "n*")
	if err != nil {
		return nil, err
	}
	var tags []string
	for line := range strings.Lines(out) {
		if _, ref, ok := strings.Cut(strings.TrimSpace(line), "\trefs/tags/"); ok {
			tags = append(tags, ref)
		}
	}
	return tags, nil
}

// tagDate returns the day upstream made tag. ls-remote carries no dates, so this
// fetches the tag without its files.
func tagDate(ctx context.Context, url, tag string) (string, error) {
	dir, err := os.MkdirTemp("", "releasewatch-")
	if err != nil {
		return "", err
	}
	defer func() { _ = os.RemoveAll(dir) }()

	ref := "refs/tags/" + tag
	if _, err := git(ctx, "init", "--quiet", "--bare", dir); err != nil {
		return "", err
	}
	if _, err := git(ctx, "-C", dir, "fetch", "--quiet", "--depth=1", "--filter=tree:0", url, ref+":"+ref); err != nil {
		return "", err
	}
	out, err := git(ctx, "-C", dir, "for-each-ref", "--format=%(creatordate:short)", ref)
	if err != nil {
		return "", err
	}
	date := strings.TrimSpace(out)
	if date == "" {
		return "", fmt.Errorf("upstream tag %s has no date", tag)
	}
	return date, nil
}

func git(ctx context.Context, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", args...)
	// A repository that asks for a login should fail the job, not hang it.
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0")
	var stderr strings.Builder
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("git %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(stderr.String()))
	}
	return string(out), nil
}
