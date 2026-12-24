package conformance

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"gitlab.com/phpboyscout/ffmpeg-wasi/internal/fixture"
)

// A filter that fills gaps makes one long run of frames from a jump in the
// timestamps. An output's window has to stop that run inside the graph: before it
// did, this job held every frame and never answered.
func TestAWindowEndsAGapFilledChain(t *testing.T) {
	t.Parallel()

	for _, a := range artifacts(t) {
		t.Run(a.String(), func(t *testing.T) {
			t.Parallel()

			ws := workspaceFor(t, a)
			clip := mp4Fixture(t, ws, a)

			wav, err := fixture.WAV(44100, 1, 5*44100)
			if err != nil {
				t.Fatal(err)
			}

			if _, err := ws.Write("tone.wav", wav); err != nil {
				t.Fatal(err)
			}

			job, err := json.Marshal(map[string]any{
				"op": "process", "version": 4,
				"inputs": []any{
					map[string]any{"path": ws.Path(clip)},
					map[string]any{"path": ws.Path("tone.wav")},
				},
				"filter": `[0:v]setpts=PTS+gte(N\,1)*50000000/TB,fps=25[v];[1:a]aresample=8000[a]`,
				"outputs": []any{map[string]any{
					"path": ws.Path("out.mkv"), "map": []any{"[v]", "[a]"},
					"video_codec": "png", "audio_codec": "pcm_s16le", "duration": 1,
				}},
			})
			if err != nil {
				t.Fatal(err)
			}

			// Short, because the failure takes memory for as long as it runs.
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()

			res, err := ws.Runner().Run(ctx, string(job))
			if ctx.Err() != nil {
				t.Fatalf("%s: still running after 10s", a)
			}

			if err != nil || res.ExitCode != 0 {
				t.Fatalf("%s: %v, exit %d: %s", a, err, res.ExitCode, res.Stderr)
			}

			// The first frame is held across the jump, so it fills the window.
			wantFrames(t, ws, a, "out.mkv", 25)
		})
	}
}
