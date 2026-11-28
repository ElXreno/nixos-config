package cli

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAntigravityHookCLI(t *testing.T) {
	dir := t.TempDir()
	home := filepath.Join(dir, "home")
	repo := filepath.Join(dir, "repo")
	storeDir := filepath.Join(home, ".local", "share", "agent-memory")
	for _, d := range []string{home, repo, storeDir} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	cfgPath := filepath.Join(dir, "guard.json")
	cfgData, err := json.Marshal(map[string]any{
		"harness":        "antigravity",
		"home":           home,
		"journal":        filepath.Join(dir, "state", "antigravity.jsonl"),
		"scratchBase":    filepath.Join(dir, "scratch"),
		"reposRoot":      filepath.Join(home, "repos"),
		"avoidRoots":     []string{home, "/tmp"},
		"protectedRepos": []string{"github.com/ElXreno/nixos-config"},
		"agentStores":    []string{storeDir},
		"deniedWrites": []map[string]string{
			{"path": "/proc/sys/vm/drop_caches", "reason": "never drop caches"},
		},
		"power": map[string]any{"enable": false},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cfgPath, cfgData, 0o600); err != nil {
		t.Fatal(err)
	}

	now := time.Date(2026, 11, 29, 0, 0, 0, 0, time.UTC)
	runHook := func(payload map[string]any) (int, string, string) {
		raw, err := json.Marshal(payload)
		if err != nil {
			t.Fatal(err)
		}
		var out, errb bytes.Buffer
		code := Run([]string{"--config", cfgPath, "hook"}, Env{
			Stdin:  bytes.NewReader(raw),
			Stdout: &out,
			Stderr: &errb,
			Getenv: func(k string) string {
				if k == "HOME" {
					return home
				}
				return ""
			},
			Now:   func() time.Time { return now },
			Getwd: func() (string, error) { return repo, nil },
		})
		return code, strings.TrimSpace(out.String()), errb.String()
	}

	code, out, _ := runHook(map[string]any{
		"conversationId": "c1",
		"cwd":            repo,
		"hookEventName":  "PreToolUse",
		"toolCall": map[string]any{
			"id":   "t1",
			"name": "run_command",
			"args": map[string]any{"CommandLine": "echo 3 > /proc/sys/vm/drop_caches"},
		},
	})
	if code != 0 || !strings.Contains(out, `"decision":"deny"`) {
		t.Fatalf("deny drop_caches: code=%d out=%q", code, out)
	}

	code, out, _ = runHook(map[string]any{
		"conversationId": "c1",
		"cwd":            repo,
		"hookEventName":  "PreToolUse",
		"toolCall": map[string]any{
			"id":   "t2",
			"name": "run_command",
			"args": map[string]any{"CommandLine": "rg -rn foo ."},
		},
	})
	if code != 0 || !strings.Contains(out, `"decision":"allow"`) || !strings.Contains(out, `"CommandLine":"rg -n foo ."`) {
		t.Fatalf("rewrite rg: code=%d out=%q", code, out)
	}

	code, out, _ = runHook(map[string]any{
		"conversationId": "c1",
		"cwd":            repo,
		"hookEventName":  "PreInvocation",
	})
	if code != 0 || !strings.Contains(out, `"injectSteps"`) || !strings.Contains(out, "rg -n foo .") {
		t.Fatalf("pre-invocation drain: code=%d out=%q", code, out)
	}

	code, out, _ = runHook(map[string]any{
		"conversationId": "c1",
		"cwd":            repo,
		"hookEventName":  "PreToolUse",
		"toolCall": map[string]any{
			"id":   "t3",
			"name": "read_file",
			"args": map[string]any{"Path": filepath.Join(storeDir, "mem.db")},
		},
	})
	if code != 0 || !strings.Contains(out, `"decision":"force_ask"`) {
		t.Fatalf("mem-agent read_file: code=%d out=%q", code, out)
	}

	code, out, _ = runHook(map[string]any{
		"conversationId": "c1",
		"cwd":            repo,
		"hookEventName":  "PostToolUse",
	})
	if code != 0 || out != "{}" {
		t.Fatalf("post-tool-use: code=%d out=%q", code, out)
	}
}
