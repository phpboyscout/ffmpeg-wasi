package conformance

import (
	"os"
	"path/filepath"
	"slices"
	"testing"

	"gitlab.com/phpboyscout/ffmpeg-wasi/internal/engine"
)

// TestNoticesListWhatTheEngineContains compares the licence notices the build
// collected from the link map with the libraries each kind of engine is meant to
// carry. Released engines are published without the per-engine
// directories, so a set that has none is skipped.
func TestNoticesListWhatTheEngineContains(t *testing.T) {
	for _, a := range artifacts(t) {
		t.Run(a.String(), func(t *testing.T) {
			root := filepath.Join(filepath.Dir(a.Path), "notices")
			if _, err := os.Stat(root); err != nil {
				t.Skip("these engines carry no collected notices")
			}

			entries, err := os.ReadDir(filepath.Join(root, filepath.Base(a.Path)))
			if err != nil {
				t.Fatalf("no notices were collected for this engine: %v", err)
			}
			var got []string
			for _, e := range entries {
				got = append(got, e.Name())
			}

			want := wantNotices(a)
			slices.Sort(got)
			slices.Sort(want)
			if !slices.Equal(got, want) {
				t.Errorf("notices name the wrong libraries\n got %v\nwant %v", got, want)
			}
		})
	}
}

func wantNotices(a engine.Artifact) []string {
	want := []string{"ffmpeg-wasi", "cjson", "ffmpeg", "openh264"}
	if a.Target == "wasm" {
		want = append(want, "zlib", "wasi-libc", "llvm")
	}
	if a.Variant == "gpl" {
		want = append(want, "x264")
	}
	if a.Profile != "lean" {
		want = append(want, "opus", "lame", "ogg", "vorbis", "webp", "libvpx",
			"freetype", "harfbuzz", "fribidi", "libass", "dav1d")
	}
	if a.Profile == "full" {
		want = append(want, "svtav1")
		if a.Variant == "gpl" {
			want = append(want, "x265")
		}
	}
	return want
}
