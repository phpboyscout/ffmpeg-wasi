package buildlist

import (
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

func writeFile(t *testing.T, path, body string) {
	t.Helper()

	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}

	if err := os.WriteFile(path, []byte(body), 0o755); err != nil {
		t.Fatal(err)
	}
}

// runScript runs one of the build scripts in dir and returns its exit status.
func runScript(t *testing.T, dir string, env []string, script string, args ...string) (int, string) {
	t.Helper()

	path, err := filepath.Abs(filepath.Join("../../build", script))
	if err != nil {
		t.Fatal(err)
	}

	cmd := exec.Command("sh", append([]string{path}, args...)...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), env...)

	out, err := cmd.CombinedOutput()
	if cmd.ProcessState == nil {
		t.Fatal(err)
	}

	return cmd.ProcessState.ExitCode(), string(out)
}

func TestNoticesCollectKnowsEveryArchive(t *testing.T) {
	const ffmpeg = "/ffmpeg/libavcodec/libavcodec.a(allcodecs.o)\n"

	for name, tc := range map[string]struct{ linkMap, refusal string }{
		"known":           {linkMap: ffmpeg},
		"unknown archive": {linkMap: ffmpeg + "/opt/lib/libmystery.a(a.o)\n", refusal: "libmystery.a"},
		"no FFmpeg":       {linkMap: "/usr/lib/libgcc.a(a.o)\n", refusal: "names no FFmpeg archive"},
	} {
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			env := []string{"PREFIX=" + dir, "FFMPEG_SRC=" + dir}

			for _, f := range []string{"LICENSE.md", "COPYING.LGPLv2.1", "COPYING.GPLv2"} {
				writeFile(t, filepath.Join(dir, f), "licence\n")
			}

			writeFile(t, filepath.Join(dir, "sources/ffmpeg"), "https://example.invalid n1\n")
			writeFile(t, filepath.Join(dir, "engine.map"), tc.linkMap)

			code, out := runScript(t, dir, env, "notices.sh", "collect", "engine.map", filepath.Join(dir, "ffmpeg-wasi-lgpl.wasm"))
			checkRefusal(t, code, out, tc.refusal)
		})
	}
}

func TestNoticesRenderCoversEveryEngine(t *testing.T) {
	const lgpl, gpl = "ffmpeg-wasi-lgpl.wasm", "ffmpeg-wasi-gpl.wasm"

	about := func(engine string) string { return "notices/" + engine + "/ffmpeg/ABOUT" }

	for name, tc := range map[string]struct {
		files   map[string]string
		refusal string
	}{
		"agreeing": {files: map[string]string{lgpl: "", gpl: "", about(lgpl): "FFmpeg\n", about(gpl): "FFmpeg\n"}},
		"disagreeing": {
			files:   map[string]string{lgpl: "", gpl: "", about(lgpl): "FFmpeg\n", about(gpl): "FFmpeg, changed\n"},
			refusal: "disagree",
		},
		"one not collected": {
			files:   map[string]string{lgpl: "", gpl: "", about(lgpl): "FFmpeg\n"},
			refusal: gpl + " has no collected notices",
		},
		"no engines": {files: map[string]string{about(lgpl): "FFmpeg\n"}, refusal: "no engines"},
	} {
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			for path, body := range tc.files {
				writeFile(t, filepath.Join(dir, path), body)
			}

			code, out := runScript(t, dir, nil, "notices.sh", "render", dir)
			checkRefusal(t, code, out, tc.refusal)
		})
	}
}

// signingAssets lists the engine files sign-release.sh signs, and the engines
// among them without their compressed copies.
func signingAssets(t *testing.T) (assets, engines []string) {
	t.Helper()

	script, err := os.ReadFile("../../build/sign-release.sh")
	if err != nil {
		t.Fatal(err)
	}

	_, sums, ok := strings.Cut(string(script), "\nsha256sum ")
	if !ok {
		t.Fatal("sign-release.sh no longer lists its assets with sha256sum")
	}

	sums, _, _ = strings.Cut(sums, "> checksums.txt")
	assets = regexp.MustCompile(`ffmpeg-wasi-\S+`).FindAllString(sums, -1)

	for _, a := range assets {
		if !strings.HasSuffix(a, ".gz") {
			engines = append(engines, a)
		}
	}

	if len(engines) != 10 {
		t.Fatalf("found %d engines in sign-release.sh, want 10: %v", len(engines), engines)
	}

	return assets, engines
}

// checkSigning runs sign-release.sh over a full set of assets, with notices for
// the covered engines and any stub commands ahead of the real ones on PATH.
func checkSigning(t *testing.T, covered []string, stubs map[string]string, refusal string) {
	t.Helper()

	version, err := exec.Command("sh", "../../build/ffmpeg-version.sh").Output()
	if err != nil {
		t.Fatal(err)
	}

	dir := t.TempDir()
	assets, _ := signingAssets(t)

	for _, a := range assets {
		writeFile(t, filepath.Join(dir, a), a)
	}

	var notices strings.Builder
	for _, e := range covered {
		notices.WriteString(e + " (LGPL-2.1-or-later)\n")
	}

	writeFile(t, filepath.Join(dir, "THIRD_PARTY_NOTICES.txt"), notices.String())
	writeFile(t, filepath.Join(dir, "bin/sigillum"), "#!/bin/sh\necho called >> signed\n")

	for name, body := range stubs {
		writeFile(t, filepath.Join(dir, "bin", name), "#!/bin/sh\n"+body+"\n")
	}

	env := []string{
		"PATH=" + filepath.Join(dir, "bin") + ":" + os.Getenv("PATH"),
		"CI_COMMIT_TAG=" + strings.TrimSpace(string(version)) + "-1", "CI_COMMIT_SHA=0",
		"SIGNING_KEY_ALIAS=alias/none", "AWS_REGION=none", "SIGNING_KEY_NAME=none",
		"SIGNING_KEY_EMAIL=none", "SIGNING_KEY_CREATED=2026-01-01T00:00:00Z",
	}

	code, out := runScript(t, dir, env, "sign-release.sh")
	checkRefusal(t, code, out, refusal)

	_, err = os.Stat(filepath.Join(dir, "signed"))
	if signed := err == nil; signed != (refusal == "") {
		t.Errorf("signed = %v, want %v", signed, refusal == "")
	}
}

func TestSigningNeedsNoticesForEveryEngine(t *testing.T) {
	_, engines := signingAssets(t)

	t.Run("all covered", func(t *testing.T) { checkSigning(t, engines, nil, "") })

	for i, missing := range engines {
		t.Run("without "+missing, func(t *testing.T) {
			covered := slices.Delete(slices.Clone(engines), i, i+1)
			checkSigning(t, covered, nil, "does not cover "+missing)
		})
	}
}

func TestSigningRefusesWhenNoEngineWasChecked(t *testing.T) {
	_, engines := signingAssets(t)

	checkSigning(t, engines, map[string]string{"sha256sum": "echo 0  provenance.json"}, "names no engine")
}

// The check once read its list through a pipe, where a failing awk went unseen.
func TestSigningChecksNoticesWithoutAwk(t *testing.T) {
	_, engines := signingAssets(t)

	checkSigning(t, engines[1:], map[string]string{"awk": "exit 127"}, "does not cover "+engines[0])
}

func checkRefusal(t *testing.T, code int, out, refusal string) {
	t.Helper()

	switch {
	case refusal == "" && code != 0:
		t.Errorf("exit %d: %s", code, out)
	case refusal != "" && (code == 0 || !strings.Contains(out, refusal)):
		t.Errorf("exit %d, want a refusal naming %q: %s", code, refusal, out)
	}
}
