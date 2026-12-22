// Command releasewatch raises a ticket when upstream FFmpeg has a release newer than
// the one build/ffmpeg-version.txt builds (ffmpeg-wasi#80).
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"time"
)

const label = "priority::high"

const description = `FFmpeg %[1]s was tagged on %[2]s, and the engine builds %[3]s. The engine tracks the latest FFmpeg release.

- Upstream tag: https://github.com/FFmpeg/FFmpeg/releases/tag/%[1]s
- Changelog: https://github.com/FFmpeg/FFmpeg/blob/%[1]s/Changelog

**Version.** Upstream's ` + "`%[1]s`" + ` is ` + "`%[4]s`" + ` in ` + "`build/ffmpeg-version.txt`" + `, which always has three parts, and it ships as ` + "`%[4]s-N`" + `.

**Shape of the work.** #79, the upgrade to 9.1, is the worked example: bump the version, check that the patches still apply, build all ten artefacts, and run conformance and memcheck on them.

Raised by the release watch (#80). Keep the title as it is, because the watch finds this ticket by it.
`

type config struct {
	built, upstream string
	tracker         *tracker
	dryRun          bool
}

func main() {
	var c config
	flag.StringVar(&c.built, "built", "", "the FFmpeg version the engine builds, e.g. n9.1.0")
	flag.StringVar(&c.upstream, "upstream", "https://github.com/FFmpeg/FFmpeg", "FFmpeg's git repository")
	flag.BoolVar(&c.dryRun, "dry-run", false, "print the ticket instead of raising it; needs no token")
	flag.Parse()
	c.tracker = newTracker(
		envOr("CI_API_V4_URL", "https://gitlab.com/api/v4"),
		envOr("CI_PROJECT_PATH", "phpboyscout/ffmpeg-wasi"),
		os.Getenv("REPORTER_TOKEN"),
	)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	if err := run(ctx, c, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "releasewatch:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, c config, out io.Writer) error {
	// Checked before looking, or a missing token would stay hidden until a release.
	if c.tracker.token == "" && !c.dryRun {
		return errors.New("REPORTER_TOKEN is not set, so a ticket could not be raised")
	}
	built, ok := parseVersion(c.built)
	if !ok {
		return fmt.Errorf("-built %q is not an FFmpeg release", c.built)
	}
	tags, err := upstreamTags(ctx, c.upstream)
	if err != nil {
		return err
	}
	tag, err := newest(tags, built)
	if err != nil {
		return err
	}
	latest, _ := parseVersion(tag)

	title := ticketTitle(tag)
	// Searched even when up to date, so a dead token fails now and not at the next release.
	existing, err := c.tracker.find(ctx, title)
	if err != nil {
		return err
	}
	if !latest.newerThan(built) {
		_, err = fmt.Fprintf(out, "up to date: building %s, and upstream's newest release is %s\n", c.built, tag)
		return err
	}
	if existing != nil {
		_, err = fmt.Fprintf(out, "%s is out, and %s (%s) already covers it\n", tag, existing.WebURL, existing.State)
		return err
	}

	date, err := tagDate(ctx, c.upstream, tag)
	if err != nil {
		return err
	}
	body := fmt.Sprintf(description, tag, date, built.ours(), latest.ours())
	if c.dryRun {
		_, err = fmt.Fprintf(out, "dry run, nothing raised. Would raise, labelled %s:\n\n%s\n\n%s", label, title, body)
		return err
	}
	made, err := c.tracker.create(ctx, title, body, label)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintf(out, "raised %s for %s\n", made.WebURL, tag)
	return err
}

func envOr(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}
