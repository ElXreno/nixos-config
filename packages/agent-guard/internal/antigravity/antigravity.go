package antigravity

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"agent-guard/internal/call"
	"agent-guard/internal/guard"
	"agent-guard/internal/harness"
	"agent-guard/internal/verdict"
)

const (
	Allow         = `{"decision":"allow"}`
	Empty         = `{}`
	noteRetention = 10 * time.Minute
	maxNoteFiles  = 32
	noteSuffix    = ".txt"
	tmpPrefix     = ".tmp-"
	stampLen      = 20
)

type ToolCall struct {
	ID   string          `json:"id"`
	Name string          `json:"name"`
	Args json.RawMessage `json:"args"`
}

type Input struct {
	ConversationID string    `json:"conversationId"`
	WorkspacePaths []string  `json:"workspacePaths"`
	TranscriptPath string    `json:"transcriptPath"`
	Cwd            string    `json:"cwd"`
	HookEventName  string    `json:"hookEventName"`
	LastUserInput  string    `json:"lastUserInput"`
	ToolCall       *ToolCall `json:"toolCall"`
	Error          string    `json:"error"`
}

func Read(r io.Reader) (Input, error) {
	var in Input
	if err := json.NewDecoder(r).Decode(&in); err != nil {
		return in, err
	}
	return in, nil
}

func (in Input) cwd() string {
	if in.Cwd != "" {
		return in.Cwd
	}
	if len(in.WorkspacePaths) > 0 {
		return in.WorkspacePaths[0]
	}
	return ""
}

func (in Input) Envelope() call.Call {
	c := call.Call{
		Harness: harness.Antigravity,
		Event:   in.HookEventName,
		Session: in.ConversationID,
		Cwd:     in.cwd(),
	}
	if in.ToolCall != nil {
		c.Tool = in.ToolCall.Name
		c.CallID = in.ToolCall.ID
	}
	return c
}

type replacementChunk struct {
	TargetContent      string `json:"TargetContent"`
	ReplacementContent string `json:"ReplacementContent"`
	AllowMultiple      bool   `json:"AllowMultiple"`
}

func Decode(in Input) (call.Call, error) {
	if in.ToolCall == nil {
		return in.Envelope(), nil
	}
	c, err := DecodeTool(in.ToolCall.Name, in.ToolCall.Args)
	c.Harness = harness.Antigravity
	c.Event = in.HookEventName
	c.Session = in.ConversationID
	c.CallID = in.ToolCall.ID
	if c.Cwd == "" {
		c.Cwd = in.cwd()
	}
	return c, err
}

func DecodeTool(name string, raw json.RawMessage) (call.Call, error) {
	c := call.Call{Tool: name}
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 || bytes.Equal(raw, []byte("null")) {
		raw = []byte("{}")
	}
	if raw[0] != '{' {
		return c, errors.New("toolCall.args is not an object")
	}
	switch name {
	case "run_command":
		var b struct {
			CommandLine string `json:"CommandLine"`
			Cwd         string `json:"Cwd"`
		}
		if err := json.Unmarshal(raw, &b); err != nil {
			return c, fmt.Errorf("args of %s: %w", name, err)
		}
		c.Kind, c.Command = call.Shell, b.CommandLine
		if b.Cwd != "" {
			c.Cwd = b.Cwd
		}
	case "write_file":
		var w struct {
			Path    string `json:"Path"`
			Content string `json:"Content"`
		}
		if err := json.Unmarshal(raw, &w); err != nil {
			return c, fmt.Errorf("args of %s: %w", name, err)
		}
		c.Kind = call.Write
		c.Change = call.Change{Path: w.Path, Write: true, Content: w.Content}
	case "write_to_file":
		var w struct {
			TargetFile  string `json:"TargetFile"`
			CodeContent string `json:"CodeContent"`
		}
		if err := json.Unmarshal(raw, &w); err != nil {
			return c, fmt.Errorf("args of %s: %w", name, err)
		}
		c.Kind = call.Write
		c.Change = call.Change{Path: w.TargetFile, Write: true, Content: w.CodeContent}
	case "edit_file":
		var e struct {
			Path        string `json:"Path"`
			Target      string `json:"Target"`
			Replacement string `json:"Replacement"`
		}
		if err := json.Unmarshal(raw, &e); err != nil {
			return c, fmt.Errorf("args of %s: %w", name, err)
		}
		c.Kind = call.Edit
		c.Change = call.Change{
			Path:  e.Path,
			Pairs: []call.Pair{{Old: e.Target, New: e.Replacement, All: true}},
		}
	case "replace_file_content":
		var e struct {
			TargetFile         string `json:"TargetFile"`
			TargetContent      string `json:"TargetContent"`
			ReplacementContent string `json:"ReplacementContent"`
			AllowMultiple      bool   `json:"AllowMultiple"`
		}
		if err := json.Unmarshal(raw, &e); err != nil {
			return c, fmt.Errorf("args of %s: %w", name, err)
		}
		c.Kind = call.Edit
		c.Change = call.Change{
			Path:  e.TargetFile,
			Pairs: []call.Pair{{Old: e.TargetContent, New: e.ReplacementContent, All: e.AllowMultiple}},
		}
	case "multi_replace_file_content":
		var e struct {
			TargetFile        string             `json:"TargetFile"`
			ReplacementChunks []replacementChunk `json:"ReplacementChunks"`
		}
		if err := json.Unmarshal(raw, &e); err != nil {
			return c, fmt.Errorf("args of %s: %w", name, err)
		}
		c.Kind = call.Edit
		pairs := make([]call.Pair, 0, len(e.ReplacementChunks))
		for _, ch := range e.ReplacementChunks {
			pairs = append(pairs, call.Pair{Old: ch.TargetContent, New: ch.ReplacementContent, All: ch.AllowMultiple})
		}
		c.Change = call.Change{Path: e.TargetFile, Pairs: pairs}
	default:
		var fields map[string]json.RawMessage
		if err := json.Unmarshal(raw, &fields); err != nil {
			return c, fmt.Errorf("args of %s: %w", name, err)
		}
		str := func(keys ...string) string {
			for _, k := range keys {
				var s string
				if json.Unmarshal(fields[k], &s) == nil && s != "" {
					return s
				}
			}
			return ""
		}
		c.Command = str("CommandLine", "command")
		c.Change.Path = str("Path", "TargetFile", "AbsolutePath", "SearchPath", "SearchDirectory", "DirectoryPath", "file_path", "path")
		c.URL = str("Url", "url")
	}
	return c, nil
}

type toolOutput struct {
	Decision  string         `json:"decision"`
	Reason    string         `json:"reason,omitempty"`
	Overwrite map[string]any `json:"overwrite,omitempty"`
}

type systemMessage struct {
	SystemMessage string `json:"systemMessage"`
}

type injectStep struct {
	SystemMessage *systemMessage `json:"systemMessage,omitempty"`
}

type injectOutput struct {
	InjectSteps []injectStep `json:"injectSteps,omitempty"`
}

func EncodePreTool(d guard.Decision) (string, string) {
	switch d.Outcome {
	case verdict.Deny.Outcome():
		return marshal(toolOutput{Decision: "deny", Reason: d.Denial()}), ""
	case verdict.Rewrite:
		ctx := d.Context()
		return marshal(toolOutput{
			Decision:  "allow",
			Overwrite: map[string]any{"CommandLine": d.Command},
			Reason:    ctx,
		}), ctx
	case verdict.Ask.Outcome():
		return marshal(toolOutput{Decision: "force_ask", Reason: d.Reason()}), d.Context()
	case verdict.Advise.Outcome():
		return Allow, d.Context()
	}
	return Allow, ""
}

func EncodePreInvocation(notes ...string) string {
	var parts []string
	for _, n := range notes {
		if s := strings.TrimSpace(n); s != "" {
			parts = append(parts, s)
		}
	}
	if len(parts) == 0 {
		return Empty
	}
	return marshal(injectOutput{
		InjectSteps: []injectStep{
			{SystemMessage: &systemMessage{SystemMessage: strings.Join(parts, "\n\n")}},
		},
	})
}

func Write(w io.Writer, out string) int {
	if out != "" {
		_, _ = fmt.Fprintln(w, out)
	}
	return 0
}

func marshal(v any) string {
	var b strings.Builder
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
	return strings.TrimSpace(b.String())
}

func sessionKey(session string) string {
	sum := sha256.Sum256([]byte(session))
	return hex.EncodeToString(sum[:12])
}

func stamp(t time.Time) string {
	n := t.UnixNano()
	if n < 0 {
		n = 0
	}
	s := strconv.FormatInt(n, 10)
	return strings.Repeat("0", max(stampLen-len(s), 0)) + s
}

func QueueNote(dir, session, note string, now time.Time) {
	note = strings.TrimSpace(note)
	if dir == "" || session == "" || note == "" {
		return
	}
	sdir := filepath.Join(dir, sessionKey(session))
	if os.MkdirAll(sdir, 0o700) != nil {
		return
	}
	var salt [4]byte
	_, _ = rand.Read(salt[:])
	name := fmt.Sprintf("%s-%d%s%s", stamp(now), os.Getpid(), hex.EncodeToString(salt[:]), noteSuffix)
	tmp := filepath.Join(sdir, tmpPrefix+name)
	if os.WriteFile(tmp, []byte(note), 0o600) != nil {
		return
	}
	if os.Rename(tmp, filepath.Join(sdir, name)) != nil {
		_ = os.Remove(tmp)
		return
	}
	trimNotes(sdir, now)
}

func parseNoteStamp(name string) (time.Time, bool) {
	if strings.HasPrefix(name, tmpPrefix) || !strings.HasSuffix(name, noteSuffix) || len(name) <= stampLen || name[stampLen] != '-' {
		return time.Time{}, false
	}
	ns, err := strconv.ParseInt(name[:stampLen], 10, 64)
	if err != nil {
		return time.Time{}, false
	}
	return time.Unix(0, ns), true
}

func trimNotes(sdir string, now time.Time) {
	ents, err := os.ReadDir(sdir)
	if err != nil {
		return
	}
	var live []string
	for _, e := range ents {
		if e.IsDir() {
			continue
		}
		name := e.Name()
		ts, ok := parseNoteStamp(name)
		if !ok {
			if info, err := e.Info(); err == nil && time.Since(info.ModTime()) > noteRetention {
				_ = os.Remove(filepath.Join(sdir, name))
			}
			continue
		}
		if now.Sub(ts) > noteRetention {
			_ = os.Remove(filepath.Join(sdir, name))
			continue
		}
		live = append(live, name)
	}
	sort.Strings(live)
	for len(live) > maxNoteFiles {
		_ = os.Remove(filepath.Join(sdir, live[0]))
		live = live[1:]
	}
}

func DrainNotes(dir, session string, now time.Time) []string {
	if dir == "" || session == "" {
		return nil
	}
	sdir := filepath.Join(dir, sessionKey(session))
	ents, err := os.ReadDir(sdir)
	if errors.Is(err, fs.ErrNotExist) || err != nil {
		return nil
	}
	var names []string
	for _, e := range ents {
		if !e.IsDir() && !strings.HasPrefix(e.Name(), tmpPrefix) && strings.HasSuffix(e.Name(), noteSuffix) {
			names = append(names, e.Name())
		}
	}
	sort.Strings(names)
	var out []string
	for _, n := range names {
		ts, ok := parseNoteStamp(n)
		if !ok {
			continue
		}
		p := filepath.Join(sdir, n)
		if now.Sub(ts) > noteRetention {
			_ = os.Remove(p)
			continue
		}
		claimed := p + ".claimed-" + strconv.Itoa(os.Getpid())
		if os.Rename(p, claimed) != nil {
			continue
		}
		data, err := os.ReadFile(claimed)
		_ = os.Remove(claimed)
		if err != nil {
			continue
		}
		if s := strings.TrimSpace(string(data)); s != "" {
			out = append(out, s)
		}
	}
	return out
}
