package hook

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"mem/internal/statefile"
)

func agyJSON(t *testing.T, v any) string {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func decodeAgyInject(t *testing.T, raw string) string {
	t.Helper()
	var out antigravityInjectOutput
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		t.Fatalf("invalid inject json %q: %v", raw, err)
	}
	var parts []string
	for _, s := range out.InjectSteps {
		if s.SystemMessage != nil {
			parts = append(parts, s.SystemMessage.SystemMessage)
		}
	}
	return strings.Join(parts, "\n")
}

func decodeAgyTool(t *testing.T, raw string) antigravityToolOutput {
	t.Helper()
	var out antigravityToolOutput
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		t.Fatalf("invalid tool json %q: %v", raw, err)
	}
	return out
}

func TestAntigravitySessionStartAndPreInvocation(t *testing.T) {
	sb := newSandbox(t)
	sb.seed(t)
	repo := filepath.Join(sb.root, "repos", "nixos-config")
	trPath := filepath.Join(sb.root, "agy-transcript.jsonl")
	tr := strings.Join([]string{
		`{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"<USER_REQUEST>\nCan I git push the commit to the remote now, or do I wait for your authorization first?\n</USER_REQUEST>"}`,
	}, "\n") + "\n"
	if err := os.WriteFile(trPath, []byte(tr), 0o644); err != nil {
		t.Fatal(err)
	}

	code, out, errs := sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-1",
		"workspacePaths": []string{repo},
		"transcriptPath": trPath,
		"hookEventName":  "SessionStart",
	}), SessionStart, "--harness", "antigravity", "--no-usage")
	if code != 0 || errs != "" {
		t.Fatalf("session-start code=%d errs=%q", code, errs)
	}
	got := decodeAgyInject(t, out)
	for _, want := range []string{"smok-apex-d2", "impermanence-state-dirs"} {
		if !strings.Contains(got, want) {
			t.Errorf("session-start output lacks %q:\n%s", want, got)
		}
	}

	preIn := agyJSON(t, map[string]any{
		"conversationId": "conv-1",
		"workspacePaths": []string{repo},
		"transcriptPath": trPath,
		"hookEventName":  "PreInvocation",
		"invocationNum":  0,
		"lastUserInput":  "<USER_REQUEST>\nCan I git push the commit to the remote now, or do I wait for your authorization first?\n</USER_REQUEST>",
	})
	code, out, _ = sb.run(preIn, PreInvocation, "--harness", "antigravity")
	if code != 0 {
		t.Fatalf("pre-invocation 0 code=%d", code)
	}
	got = decodeAgyInject(t, out)
	if !strings.Contains(got, "no-push-default") {
		t.Errorf("pre-invocation 0 lacks no-push-default:\n%s", got)
	}

	code, out, _ = sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-1",
		"workspacePaths": []string{repo},
		"transcriptPath": trPath,
		"hookEventName":  "PreInvocation",
		"invocationNum":  1,
		"lastUserInput":  "Can I git push the commit to the remote now, or do I wait for your authorization first?",
	}), PreInvocation, "--harness", "antigravity")
	if code != 0 || strings.TrimSpace(out) != "{}" {
		t.Errorf("pre-invocation 1 want {}, got code=%d out=%q", code, out)
	}

	tr += `{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","content":"The ZFS ARC grows to half of RAM when zfs_arc_max is unset."}` + "\n"
	tr += `{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"why?"}` + "\n"
	if err := os.WriteFile(trPath, []byte(tr), 0o644); err != nil {
		t.Fatal(err)
	}
	code, out, _ = sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-1",
		"workspacePaths": []string{repo},
		"transcriptPath": trPath,
		"hookEventName":  "PreInvocation",
		"invocationNum":  2,
		"lastUserInput":  "why?",
	}), PreInvocation, "--harness", "antigravity")
	if code != 0 {
		t.Fatalf("pre-invocation 2 code=%d", code)
	}
	got = decodeAgyInject(t, out)
	if !strings.Contains(got, "zfs-arc-ram") {
		t.Errorf("short prompt failed to pull PLANNER_RESPONSE tail, got:\n%s", got)
	}

	turns := sb.turns(t)
	if len(turns) < 3 {
		t.Fatalf("want at least 3 turns, got %d", len(turns))
	}
	for _, tl := range turns {
		if tl.Harness != "antigravity" {
			t.Errorf("turn harness=%q, want antigravity", tl.Harness)
		}
	}
}

func TestAntigravityPreToolUseDenyAndTriggerDelivery(t *testing.T) {
	sb := newSandbox(t)
	sb.seed(t)
	repo := filepath.Join(sb.root, "repos", "nixos-config")

	code, out, _ := sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-2",
		"cwd":            repo,
		"hookEventName":  "PreToolUse",
		"toolCall": map[string]any{
			"id":   "t1",
			"name": "edit_file",
			"args": map[string]any{"Path": filepath.Join(sb.vars["HOME"], ".claude", "memory-core.md")},
		},
	}), PreToolUse, "--harness", "antigravity")
	if code != 0 {
		t.Fatalf("pre-tool-use deny code=%d", code)
	}
	resp := decodeAgyTool(t, out)
	if resp.Decision != "deny" || !strings.Contains(resp.Reason, "mem put") {
		t.Errorf("deny resp = %+v", resp)
	}

	code, out, _ = sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-2",
		"cwd":            repo,
		"hookEventName":  "PreToolUse",
		"toolCall": map[string]any{
			"id":   "t2",
			"name": "run_command",
			"args": map[string]any{"CommandLine": "flydigictl send 0xdf"},
		},
	}), PreToolUse, "--harness", "antigravity")
	if code != 0 {
		t.Fatalf("pre-tool-use trigger code=%d", code)
	}
	resp = decodeAgyTool(t, out)
	if resp.Decision != "allow" {
		t.Errorf("trigger resp = %+v, want allow", resp)
	}

	code, out, _ = sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-2",
		"cwd":            repo,
		"hookEventName":  "PreToolUse",
		"toolCall": map[string]any{
			"id":   "t3",
			"name": "edit_file",
			"args": map[string]any{"Path": filepath.Join(sb.vars["HOME"], ".claude", "settings.json")},
		},
	}), PreToolUse, "--harness", "antigravity")
	if code != 0 || decodeAgyTool(t, out).Decision != "allow" {
		t.Fatalf("second trigger code=%d out=%q", code, out)
	}

	code, out, _ = sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-2",
		"cwd":            repo,
		"hookEventName":  "PreInvocation",
		"invocationNum":  1,
		"lastUserInput":  "",
	}), PreInvocation, "--harness", "antigravity")
	if code != 0 {
		t.Fatalf("pre-invocation drain code=%d", code)
	}
	got := decodeAgyInject(t, out)
	if !strings.Contains(got, "triggered by the previous run_command call") {
		t.Errorf("drained trigger header should say previous call:\n%s", got)
	}
	for _, want := range []string{"bs3pro-0xdf", "settings-json-copy"} {
		if !strings.Contains(got, want) {
			t.Errorf("drained triggers lack %q:\n%s", want, got)
		}
	}

	code, out, _ = sb.run(agyJSON(t, map[string]any{
		"conversationId": "conv-2",
		"cwd":            repo,
		"hookEventName":  "PreInvocation",
		"invocationNum":  2,
		"lastUserInput":  "",
	}), PreInvocation, "--harness", "antigravity")
	if code != 0 || strings.TrimSpace(out) != "{}" {
		t.Errorf("after drain want {}, got code=%d out=%q", code, out)
	}

	turns := sb.turns(t)
	var toolTurns int
	for _, tl := range turns {
		if tl.Event == statefile.EventTool {
			toolTurns++
			if tl.Harness != "antigravity" || tl.Input == "" {
				t.Errorf("tool turn %+v", tl)
			}
		}
	}
	if toolTurns != 2 {
		t.Errorf("toolTurns=%d, want 2", toolTurns)
	}
}

func TestAntigravityErrorEmitsValidJSON(t *testing.T) {
	sb := newSandbox(t)
	code, out, _ := sb.run("not json", PreToolUse, "--harness", "antigravity")
	if code != 0 || decodeAgyTool(t, out).Decision != "allow" {
		t.Errorf("bad stdin pre-tool-use: code=%d out=%q", code, out)
	}
	code, out, _ = sb.run("not json", PreInvocation, "--harness", "antigravity")
	if code != 0 || strings.TrimSpace(out) != "{}" {
		t.Errorf("bad stdin pre-invocation: code=%d out=%q", code, out)
	}
}

func TestAntigravityCheckpointResetsSeen(t *testing.T) {
	sb := newSandbox(t)
	sb.seed(t)
	repo := filepath.Join(sb.root, "repos", "nixos-config")
	trPath := filepath.Join(sb.root, "agy-compact.jsonl")
	prompt := "Can I git push the commit to the remote now, or do I wait for your authorization first?"
	tr := `{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"` + prompt + `"}` + "\n"
	if err := os.WriteFile(trPath, []byte(tr), 0o644); err != nil {
		t.Fatal(err)
	}

	preIn := func(inv int) string {
		return agyJSON(t, map[string]any{
			"conversationId": "conv-compact",
			"workspacePaths": []string{repo},
			"transcriptPath": trPath,
			"hookEventName":  "PreInvocation",
			"invocationNum":  inv,
			"lastUserInput":  prompt,
		})
	}

	code, out, _ := sb.run(preIn(0), PreInvocation, "--harness", "antigravity")
	if code != 0 || !strings.Contains(decodeAgyInject(t, out), "no-push-default") {
		t.Fatalf("first invocation want no-push-default, code=%d out=%q", code, out)
	}

	tr += `{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"` + prompt + `"}` + "\n"
	if err := os.WriteFile(trPath, []byte(tr), 0o644); err != nil {
		t.Fatal(err)
	}
	code, out, _ = sb.run(preIn(1), PreInvocation, "--harness", "antigravity")
	if code != 0 || strings.TrimSpace(out) != "{}" {
		t.Fatalf("repeat before checkpoint should stay deduplicated, code=%d out=%q", code, out)
	}

	tr += `{"step_index":2,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","content":"# Resuming from a compaction"}` + "\n"
	if err := os.WriteFile(trPath, []byte(tr), 0o644); err != nil {
		t.Fatal(err)
	}
	code, out, _ = sb.run(preIn(2), PreInvocation, "--harness", "antigravity")
	if code != 0 || !strings.Contains(decodeAgyInject(t, out), "no-push-default") {
		t.Fatalf("after checkpoint want no-push-default re-injected, code=%d out=%q", code, out)
	}

	code, out, _ = sb.run(preIn(3), PreInvocation, "--harness", "antigravity")
	if code != 0 || strings.TrimSpace(out) != "{}" {
		t.Fatalf("invocation after checkpoint mark should skip-turn, code=%d out=%q", code, out)
	}
}

func TestAntigravityTriggerToolNames(t *testing.T) {
	cases := []struct {
		name string
		args string
		want []string
	}{
		{"search_web", `{"query":"foo"}`, []string{"WebSearch", "search_web"}},
		{"grep_search", `{"Query":"bar"}`, []string{"Grep", "grep_search"}},
		{"find_by_name", `{"Pattern":"*.go"}`, []string{"Glob", "find_by_name"}},
		{"call_mcp_tool", `{"ServerName":"goal","ToolName":"draft","Arguments":{}}`, []string{"mcp__goal__draft", "call_mcp_tool"}},
		{"call_mcp_tool", `{"ServerName":"goal"}`, []string{"call_mcp_tool"}},
	}
	for _, tc := range cases {
		got := triggerToolNames(Input{ToolName: tc.name, ToolInput: json.RawMessage(tc.args)})
		if strings.Join(got, ",") != strings.Join(tc.want, ",") {
			t.Errorf("%s(%s) = %v, want %v", tc.name, tc.args, got, tc.want)
		}
	}
}
