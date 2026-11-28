package antigravity

import (
	"encoding/json"
	"path/filepath"
	"sort"

	"agent-guard/internal/harness"
	"agent-guard/internal/transcript"
)

type Source struct{}

func (Source) Files(root string, _ bool) ([]transcript.File, error) {
	paths, err := filepath.Glob(filepath.Join(root, "*", ".system_generated", "logs", "transcript.jsonl"))
	if err != nil {
		return nil, err
	}
	sort.Strings(paths)
	out := make([]transcript.File, 0, len(paths))
	for _, p := range paths {
		out = append(out, transcript.File{Path: p})
	}
	return out, nil
}

type transcriptCall struct {
	Name string                     `json:"name"`
	Args map[string]json.RawMessage `json:"args"`
}

type transcriptLine struct {
	Type      string           `json:"type"`
	ToolCalls []transcriptCall `json:"tool_calls"`
}

func normalizeArgs(raw map[string]json.RawMessage) json.RawMessage {
	if len(raw) == 0 {
		return json.RawMessage("{}")
	}
	norm := make(map[string]json.RawMessage, len(raw))
	for k, v := range raw {
		var s string
		if json.Unmarshal(v, &s) == nil && len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
			var inner string
			if json.Unmarshal([]byte(s), &inner) == nil {
				b, _ := json.Marshal(inner)
				norm[k] = b
				continue
			}
		}
		norm[k] = v
	}
	b, _ := json.Marshal(norm)
	return b
}

func (Source) Read(f transcript.File, emit func(transcript.Record)) (int, error) {
	session := filepath.Base(filepath.Dir(filepath.Dir(filepath.Dir(f.Path))))
	skipped := 0
	err := transcript.EachLine(f.Path, func(line []byte) {
		var rec transcriptLine
		if json.Unmarshal(line, &rec) != nil {
			skipped++
			return
		}
		if rec.Type != "PLANNER_RESPONSE" || len(rec.ToolCalls) == 0 {
			return
		}
		for _, tc := range rec.ToolCalls {
			args := normalizeArgs(tc.Args)
			c, err := DecodeTool(tc.Name, args)
			if err != nil {
				continue
			}
			c.Harness, c.Session = harness.Antigravity, session
			emit(transcript.Record{Harness: harness.Antigravity, Sub: f.Sub, Call: c, Key: tc.Name + "\x00" + string(args)})
		}
	})
	return skipped, err
}
