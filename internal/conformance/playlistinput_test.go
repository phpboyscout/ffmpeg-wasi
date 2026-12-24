package conformance

import (
	"context"
	"encoding/json"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"gitlab.com/phpboyscout/ffmpeg-wasi/internal/engine"
)

// An input is one media file. `inputs[].concat` is the only way to join several.

const playlistRefusal = "playlist files are not accepted as inputs"

// playlistLanes are the ways an input reaches libavformat: the real path, and on
// native the bridge as well.
func playlistLanes(a engine.Artifact) []string {
	if a.Target == "native" {
		return []string{"path", "bridge"}
	}

	return []string{"path"}
}

func playlistJob(t *testing.T, ws *engine.Workspace, a engine.Artifact, dir, lane string,
	job map[string]any,
) (engine.Result, []string) {
	t.Helper()

	spec, err := json.Marshal(job)
	if err != nil {
		t.Fatal(err)
	}

	if lane == "bridge" {
		res, h := bridged(t, a, dir, string(spec))

		return res, h.Opened()
	}

	ctx, cancel := context.WithTimeout(context.Background(), jobTimeout)
	defer cancel()

	res, err := ws.Runner().Run(ctx, string(spec))
	if err != nil {
		t.Fatalf("%s: invoking: %v", a, err)
	}

	return res, nil
}

func TestAPlaylistIsNotAnInput(t *testing.T) {
	t.Parallel()

	for _, a := range artifacts(t) {
		for _, lane := range playlistLanes(a) {
			t.Run(a.String()+"/"+lane, func(t *testing.T) {
				t.Parallel()

				dir := t.TempDir()

				ws, err := engine.NewWorkspace(dir, a)
				if err != nil {
					t.Fatal(err)
				}

				mp4Fixture(t, ws, a)

				write := func(name, body string) {
					if _, err := ws.Write(name, []byte(body)); err != nil {
						t.Fatal(err)
					}
				}

				const list = "ffconcat version 1.0\nfile clip.mkv\n"

				write("list.mp4", list)
				// Detection skips an ID3 tag, so a check of the first bytes would miss this.
				write("tagged.mp4", "ID3\x04\x00\x00\x00\x00\x00\x0a"+strings.Repeat("\x00", 10)+list)
				write("bare.txt", "file clip.mkv\n")

				in := func(name string, extra map[string]any) map[string]any {
					m := map[string]any{"path": ws.Path(name)}
					for k, v := range extra {
						m[k] = v
					}

					return m
				}
				process := func(input map[string]any) map[string]any {
					return map[string]any{"op": "process", "version": 4, "inputs": []any{input},
						"outputs": []any{map[string]any{
							"path": ws.Path("out.mkv"), "map": []any{"0:v"}, "video_codec": "copy",
						}}}
				}
				frames := func(input map[string]any) map[string]any {
					return map[string]any{"op": "frames", "version": 6, "inputs": []any{input},
						"select": map[string]any{"interval": 0.2}, "path": ws.Path("shot_%03d.png")}
				}
				probe := func(input map[string]any) map[string]any {
					return map[string]any{"op": "probe", "inputs": []any{input}}
				}
				forced := map[string]any{"format": "concat"}
				segments := func(names ...string) map[string]any {
					var s []any
					for _, n := range names {
						if a.Target == "native" && lane == "path" {
							// Without the bridge, a segment's name is taken from the root.
							s = append(s, filepath.Join(dir, n))
						} else {
							s = append(s, ws.Path(n))
						}
					}

					return map[string]any{"concat": s}
				}

				// Controls: the same jobs work on the media itself.
				for name, job := range map[string]map[string]any{
					"process": process(in("clip.mkv", nil)),
					"frames":  frames(in("clip.mkv", nil)),
					"probe":   probe(in("clip.mkv", nil)),
					"concat":  process(segments("clip.mkv", "clip.mkv")),
				} {
					res, _ := playlistJob(t, ws, a, dir, lane, job)
					if res.ExitCode != 0 || strings.Contains(res.Stdout, `"error"`) {
						t.Fatalf("control %s failed (exit %d): %s%s", name, res.ExitCode, res.Stdout, res.Stderr)
					}
				}

				for name, job := range map[string]map[string]any{
					"process, detected":       process(in("list.mp4", nil)),
					"process, behind a tag":   process(in("tagged.mp4", nil)),
					"process, small probe":    process(in("list.mp4", map[string]any{"options": map[string]any{"format_probesize": "2048"}})),
					"process, forced":         process(in("bare.txt", forced)),
					"process, first segment":  process(segments("list.mp4", "clip.mkv")),
					"process, second segment": process(segments("clip.mkv", "list.mp4")),
					"frames, detected":        frames(in("list.mp4", nil)),
					"frames, forced":          frames(in("bare.txt", forced)),
					"probe, detected":         probe(in("list.mp4", nil)),
					"probe, forced":           probe(in("bare.txt", forced)),
				} {
					res, opened := playlistJob(t, ws, a, dir, lane, job)

					if !strings.Contains(res.Stderr, playlistRefusal) {
						t.Errorf("%s: not refused (exit %d): %s%s", name, res.ExitCode, res.Stdout, res.Stderr)
					}

					// Probe reports a bad input in its reply and still exits 0. A refused
					// segment ends the join early, as any unreadable one does.
					switch {
					case strings.HasPrefix(name, "probe"):
						if !strings.Contains(res.Stdout, `"error"`) {
							t.Errorf("%s: no error in the reply: %s", name, res.Stdout)
						}
					case name != "process, second segment" && res.ExitCode == 0:
						t.Errorf("%s: exit 0", name)
					}

					if !strings.Contains(name, "segment") {
						for _, o := range opened {
							if strings.Contains(o, "clip.mkv") {
								t.Errorf("%s: clip.mkv was opened", name)
							}
						}
					}
				}
			})
		}
	}
}

// The subtitles filter opens its own file, so inputs[] checks do not reach it.
func TestTheSubtitlesFilterOpensOnlySubtitleFormats(t *testing.T) {
	t.Parallel()

	for _, a := range artifacts(t) {
		for _, lane := range playlistLanes(a) {
			t.Run(a.String()+"/"+lane, func(t *testing.T) {
				t.Parallel()

				caps, err := engine.Query(context.Background(), a.Runner())
				if err != nil {
					t.Fatal(err)
				}

				if !slices.Contains(caps.Filters, "subtitles") {
					t.Skipf("%s has no subtitles filter", a)
				}

				dir := t.TempDir()

				ws, err := engine.NewWorkspace(dir, a)
				if err != nil {
					t.Fatal(err)
				}

				mp4Fixture(t, ws, a)

				for name, body := range map[string]string{
					"cues.srt":   subFixture,
					"list.srt":   "ffconcat version 1.0\nfile cues.srt\n",
					"tagged.srt": "ID3\x04\x00\x00\x00\x00\x00\x0a" + strings.Repeat("\x00", 10) + "ffconcat version 1.0\nfile cues.srt\n",
				} {
					if _, err := ws.Write(name, []byte(body)); err != nil {
						t.Fatal(err)
					}
				}

				carry := map[string]any{"op": "process", "version": 4,
					"inputs": []any{map[string]any{"path": ws.Path("cues.srt")}},
					"outputs": []any{map[string]any{
						"path": ws.Path("cues.mkv"), "map": []any{"0:s"}, "subtitle_codec": "copy",
					}}}
				if res, _ := playlistJob(t, ws, a, dir, lane, carry); res.ExitCode != 0 {
					t.Fatalf("putting the cues in Matroska: exit %d: %s", res.ExitCode, res.Stderr)
				}

				burn := func(name string) (engine.Result, []string) {
					return playlistJob(t, ws, a, dir, lane, map[string]any{
						"op": "process", "version": 4,
						"inputs": []any{map[string]any{"path": ws.Path("clip.mkv")}},
						"filter": "[0:v]subtitles=filename=" + ws.Path(name) + "[v]",
						"outputs": []any{map[string]any{
							"path": ws.Path("out.mkv"), "map": []any{"[v]"}, "video_codec": "mjpeg",
						}}})
				}

				for _, name := range []string{"cues.srt", "cues.mkv"} {
					if res, _ := burn(name); res.ExitCode != 0 {
						t.Errorf("%s: exit %d: %s", name, res.ExitCode, res.Stderr)
					}
				}

				for _, name := range []string{"list.srt", "tagged.srt"} {
					res, opened := burn(name)
					if res.ExitCode == 0 {
						t.Errorf("%s: accepted", name)
					}

					for _, o := range opened {
						if strings.Contains(o, "cues.srt") {
							t.Errorf("%s: cues.srt was opened", name)
						}
					}
				}
			})
		}
	}
}
