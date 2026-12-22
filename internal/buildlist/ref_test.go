package buildlist

import (
	"os/exec"
	"strings"
	"testing"
)

func TestFFmpegRefMapsOurVersionToUpstreamsTag(t *testing.T) {
	for version, want := range map[string]string{
		"n9.1.0":  "n9.1",
		"n10.0.0": "n10.0",
		"n9.1.1":  "n9.1.1",
		"n9.0.10": "n9.0.10",
		"n8.0":    "n8.0",
		"master":  "master",
	} {
		out, err := exec.Command("sh", "../../build/ffmpeg-ref.sh", version).CombinedOutput()
		if err != nil {
			t.Errorf("ffmpeg-ref.sh %s: %v: %s", version, err, out)
			continue
		}
		if got := strings.TrimSpace(string(out)); got != want {
			t.Errorf("ffmpeg-ref.sh %s = %q, want %q", version, got, want)
		}
	}
}
