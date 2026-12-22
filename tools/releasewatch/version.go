package main

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

// releaseTag admits upstream's releases and not its -dev points.
var releaseTag = regexp.MustCompile(`^n(\d+)\.(\d+)(?:\.(\d+))?$`)

// version is an FFmpeg release. Upstream leaves the patch number off a .0 release,
// so n9.1 and n9.1.0 are the same version.
type version struct{ major, minor, patch int }

func parseVersion(tag string) (version, bool) {
	m := releaseTag.FindStringSubmatch(tag)
	if m == nil {
		return version{}, false
	}
	var parts [3]int
	for i, s := range m[1:] {
		if s == "" {
			continue
		}
		n, err := strconv.Atoi(s)
		if err != nil {
			return version{}, false
		}
		parts[i] = n
	}
	return version{parts[0], parts[1], parts[2]}, true
}

func (v version) newerThan(o version) bool {
	if v.major != o.major {
		return v.major > o.major
	}
	if v.minor != o.minor {
		return v.minor > o.minor
	}
	return v.patch > o.patch
}

// ours is the three-part form build/ffmpeg-version.txt and our tags use.
func (v version) ours() string {
	return fmt.Sprintf("n%d.%d.%d", v.major, v.minor, v.patch)
}

// newest returns the highest release among upstream's tags. It fails unless the
// version we build is there too, because a list without it is not upstream's full list.
func newest(tags []string, built version) (string, error) {
	var top version
	var topTag string
	var sawBuilt bool
	for _, tag := range tags {
		v, ok := parseVersion(tag)
		if !ok {
			continue
		}
		sawBuilt = sawBuilt || v == built
		if topTag == "" || v.newerThan(top) {
			top, topTag = v, tag
		}
	}
	if !sawBuilt {
		return "", fmt.Errorf("upstream's %d tags do not include %s, the version we build", len(tags), built.ours())
	}
	return topTag, nil
}

func ticketTitle(tag string) string {
	return "Upgrade the engine to FFmpeg " + strings.TrimPrefix(tag, "n")
}
