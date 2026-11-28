package antigravity

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"agent-guard/internal/call"
	"agent-guard/internal/guard"
	"agent-guard/internal/harness"
	"agent-guard/internal/transcript"
	"agent-guard/internal/verdict"
)

func TestDecodeTools(t *testing.T) {
	c, err := Decode(Input{
		ConversationID: "conv-1",
		WorkspacePaths: []string{"/repo"},
		HookEventName:  "PreToolUse",
		ToolCall: &ToolCall{
			ID:   "t1",
			Name: "run_command",
			Args: json.RawMessage(`{"CommandLine":"rg -rn foo ."}`),
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if c.Harness != harness.Antigravity || c.Kind != call.Shell || c.Command != "rg -rn foo ." || c.Cwd != "/repo" {
		t.Fatalf("run_command call = %+v", c)
	}

	c, err = DecodeTool("edit_file", json.RawMessage(`{"Path":"/a/b.go","Target":"old","Replacement":"new"}`))
	if err != nil {
		t.Fatal(err)
	}
	if c.Kind != call.Edit || c.Change.Path != "/a/b.go" || len(c.Change.Pairs) != 1 || !c.Change.Pairs[0].All {
		t.Fatalf("edit_file call = %+v", c)
	}

	c, err = DecodeTool("write_file", json.RawMessage(`{"Path":"/a/c.md","Content":"hello"}`))
	if err != nil {
		t.Fatal(err)
	}
	if c.Kind != call.Write || !c.Change.Write || c.Change.Content != "hello" {
		t.Fatalf("write_file call = %+v", c)
	}

	c, err = DecodeTool("read_file", json.RawMessage(`{"Path":"/home/u/.local/share/agent-memory/mem.db"}`))
	if err != nil {
		t.Fatal(err)
	}
	if c.Kind != call.Other || c.Change.Path != "/home/u/.local/share/agent-memory/mem.db" {
		t.Fatalf("read_file call = %+v", c)
	}
}

func TestEncodePreToolAndPreInvocation(t *testing.T) {
	out, note := EncodePreTool(guard.Decision{
		Outcome:  verdict.Deny.Outcome(),
		Verdicts: verdict.Verdicts{{Level: verdict.Deny, Message: "blocked"}},
	})
	var resp toolOutput
	if err := json.Unmarshal([]byte(out), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.Decision != "deny" || resp.Reason != "blocked" || note != "" {
		t.Fatalf("deny = %+v note=%q", resp, note)
	}

	out, note = EncodePreTool(guard.Decision{
		Outcome: verdict.Rewrite,
		Command: "rg -n foo .",
	})
	resp = toolOutput{}
	if err := json.Unmarshal([]byte(out), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.Decision != "allow" || resp.Overwrite["CommandLine"] != "rg -n foo ." || !strings.Contains(note, "rg -n foo .") {
		t.Fatalf("rewrite = %+v note=%q", resp, note)
	}

	out, _ = EncodePreTool(guard.Decision{
		Outcome:  verdict.Ask.Outcome(),
		Verdicts: verdict.Verdicts{{Level: verdict.Ask, Message: "confirm push"}},
	})
	resp = toolOutput{}
	if err := json.Unmarshal([]byte(out), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.Decision != "force_ask" || resp.Reason != "confirm push" {
		t.Fatalf("ask = %+v", resp)
	}

	out, note = EncodePreTool(guard.Decision{
		Outcome:  verdict.Advise.Outcome(),
		Verdicts: verdict.Verdicts{{Level: verdict.Advise, Message: "on battery"}},
	})
	if out != Allow || note != "on battery" {
		t.Fatalf("advise = %q note=%q", out, note)
	}

	inj := EncodePreInvocation("first", "", "second")
	var io injectOutput
	if err := json.Unmarshal([]byte(inj), &io); err != nil {
		t.Fatal(err)
	}
	if len(io.InjectSteps) != 1 || io.InjectSteps[0].SystemMessage.SystemMessage != "first\n\nsecond" {
		t.Fatalf("inject = %+v", io)
	}
	if got := EncodePreInvocation(""); got != Empty {
		t.Fatalf("empty inject = %q", got)
	}
}

func TestNoteQueueAndSource(t *testing.T) {
	dir := t.TempDir()
	now := time.Date(2026, 11, 29, 0, 0, 0, 0, time.UTC)
	QueueNote(dir, "s1", "note one", now)
	QueueNote(dir, "s1", "note two", now.Add(time.Millisecond))
	got := DrainNotes(dir, "s1", now.Add(time.Second))
	if len(got) != 2 || got[0] != "note one" || got[1] != "note two" {
		t.Fatalf("drained = %v", got)
	}
	if again := DrainNotes(dir, "s1", now.Add(2*time.Second)); len(again) != 0 {
		t.Fatalf("second drain = %v", again)
	}

	trPath := filepath.Join(dir, "conv-9", ".system_generated", "logs", "transcript.jsonl")
	if err := os.MkdirAll(filepath.Dir(trPath), 0o755); err != nil {
		t.Fatal(err)
	}
	line := `{"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"git status\""}}]}` + "\n"
	if err := os.WriteFile(trPath, []byte(line), 0o644); err != nil {
		t.Fatal(err)
	}
	files, err := (Source{}).Files(dir, false)
	if err != nil || len(files) != 1 {
		t.Fatalf("files = %v err=%v", files, err)
	}
	var recs []transcript.Record
	skipped, err := (Source{}).Read(files[0], func(r transcript.Record) { recs = append(recs, r) })
	if err != nil || skipped != 0 || len(recs) != 1 || recs[0].Call.Command != "git status" || recs[0].Call.Session != "conv-9" {
		t.Fatalf("recs = %+v skipped=%d err=%v", recs, skipped, err)
	}
}
