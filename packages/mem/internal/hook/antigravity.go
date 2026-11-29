package hook

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"unicode/utf8"

	"mem/internal/env"
	"mem/internal/pending"
	"mem/internal/store"
)

const (
	antigravityHarness  = "antigravity"
	pendingTriggerAgent = "~antigravity-trigger"
	turnMarkPrefix      = "~turn:"
	promptMarkPrefix    = "~prompt:"
	compactMarkPrefix   = "~compact:"
	userRequestOpen     = "<USER_REQUEST>"
	userRequestClose    = "</USER_REQUEST>"
)

func (cfg config) isAntigravity() bool {
	return cfg.harness == antigravityHarness
}

type antigravityToolCall struct {
	ID   string          `json:"id"`
	Name string          `json:"name"`
	Args json.RawMessage `json:"args"`
}

type antigravityInput struct {
	ConversationID string               `json:"conversationId"`
	WorkspacePaths []string             `json:"workspacePaths"`
	TranscriptPath string               `json:"transcriptPath"`
	ModelName      string               `json:"modelName"`
	LastUserInput  string               `json:"lastUserInput"`
	HookEventName  string               `json:"hookEventName"`
	Cwd            string               `json:"cwd"`
	InvocationNum  int                  `json:"invocationNum"`
	ToolCall       *antigravityToolCall `json:"toolCall"`
	Error          string               `json:"error"`
}

type antigravitySystemMessage struct {
	SystemMessage string `json:"systemMessage"`
}

type antigravityInjectStep struct {
	SystemMessage *antigravitySystemMessage `json:"systemMessage,omitempty"`
}

type antigravityInjectOutput struct {
	InjectSteps []antigravityInjectStep `json:"injectSteps,omitempty"`
}

type antigravityToolOutput struct {
	Decision string `json:"decision"`
	Reason   string `json:"reason,omitempty"`
}

func stripUserRequest(s string) string {
	s = strings.TrimSpace(s)
	if start := strings.Index(s, userRequestOpen); start >= 0 {
		rest := s[start+len(userRequestOpen):]
		if end := strings.Index(rest, userRequestClose); end >= 0 {
			return strings.TrimSpace(rest[:end])
		}
	}
	return s
}

func readAntigravityInput(r io.Reader) (Input, error) {
	if r == nil {
		return Input{}, errors.New("no stdin")
	}
	var a antigravityInput
	dec := json.NewDecoder(io.LimitReader(r, maxInput))
	if err := dec.Decode(&a); err != nil {
		return Input{}, err
	}
	cwd := a.Cwd
	if cwd == "" && len(a.WorkspacePaths) > 0 {
		cwd = a.WorkspacePaths[0]
	}
	in := Input{
		SessionID:      a.ConversationID,
		TranscriptPath: a.TranscriptPath,
		Cwd:            cwd,
		HookEventName:  a.HookEventName,
		Source:         "startup",
		Prompt:         stripUserRequest(a.LastUserInput),
		Error:          a.Error,
	}
	if a.ToolCall != nil {
		in.ToolName = a.ToolCall.Name
		in.ToolInput = a.ToolCall.Args
	}
	return in, nil
}

func triggerToolNames(in Input) []string {
	switch in.ToolName {
	case "run_command":
		return []string{"Bash", in.ToolName}
	case "edit_file", "replace_file_content", "multi_replace_file_content":
		return []string{"Edit", in.ToolName}
	case "write_file", "write_to_file":
		return []string{"Write", in.ToolName}
	case "read_file", "view_file":
		return []string{"Read", in.ToolName}
	case "read_url_content":
		return []string{"WebFetch", in.ToolName}
	case "search_web":
		return []string{"WebSearch", in.ToolName}
	case "grep_search":
		return []string{"Grep", in.ToolName}
	case "find_by_name":
		return []string{"Glob", in.ToolName}
	case "call_mcp_tool":
		fields := inputFields(in.ToolInput)
		srv := field(fields, "ServerName")
		tool := field(fields, "ToolName")
		if srv != "" && tool != "" {
			return []string{"mcp__" + srv + "__" + tool, in.ToolName}
		}
		return []string{in.ToolName}
	case "invoke_subagent":
		return []string{"Agent", in.ToolName}
	case "run_workflow":
		return []string{"Workflow", in.ToolName}
	case "schedule":
		fields := inputFields(in.ToolInput)
		if field(fields, "CronExpression") != "" {
			return []string{"CronCreate", in.ToolName}
		}
		if len(fields["DurationSeconds"]) > 0 {
			return []string{"ScheduleWakeup", in.ToolName}
		}
		return []string{"CronCreate", "ScheduleWakeup", in.ToolName}
	default:
		return []string{in.ToolName}
	}
}

func matchTriggers(ctx context.Context, s *store.Store, in Input, subj string, loc store.Here) ([]store.TriggerHit, error) {
	names := triggerToolNames(in)
	if len(names) == 1 {
		return s.MatchTriggersAt(ctx, names[0], subj, loc)
	}
	var out []store.TriggerHit
	seen := map[string]bool{}
	for _, name := range names {
		hits, err := s.MatchTriggersAt(ctx, name, subj, loc)
		if err != nil {
			return nil, err
		}
		for _, h := range hits {
			if !seen[h.Record.Key] {
				seen[h.Record.Key] = true
				out = append(out, h)
			}
		}
	}
	return out, nil
}

func antigravityAssistantText(raw []byte) string {
	if !bytes.Contains(raw, []byte(`"PLANNER_RESPONSE"`)) {
		return ""
	}
	var l struct {
		Type    string `json:"type"`
		Content string `json:"content"`
	}
	if json.Unmarshal(raw, &l) != nil || l.Type != "PLANNER_RESPONSE" {
		return ""
	}
	return strings.TrimSpace(l.Content)
}

type antigravitySteps struct {
	userStep       int
	hasUser        bool
	checkpointStep int
	hasCheckpoint  bool
}

func scanAntigravitySteps(path string, seen func(string) bool) antigravitySteps {
	var st antigravitySteps
	if path == "" {
		return st
	}
	backward(path, transcriptScan, func(line []byte) bool {
		isUser := bytes.Contains(line, []byte(`"USER_INPUT"`))
		isCheckpoint := bytes.Contains(line, []byte(`"CHECKPOINT"`))
		if !isUser && !isCheckpoint {
			return false
		}
		var l struct {
			Type      string `json:"type"`
			StepIndex int    `json:"step_index"`
		}
		if json.Unmarshal(line, &l) != nil {
			return false
		}
		switch l.Type {
		case "CHECKPOINT":
			if !st.hasCheckpoint {
				st.checkpointStep = l.StepIndex
				st.hasCheckpoint = true
			}
			return st.hasUser
		case "USER_INPUT":
			if !st.hasUser {
				st.userStep = l.StepIndex
				st.hasUser = true
			}
			if seen != nil && seen(fmt.Sprintf("%s%d", turnMarkPrefix, l.StepIndex)) {
				return true
			}
		}
		return false
	})
	return st
}

func antigravityTurnMark(in Input, st antigravitySteps) string {
	if st.hasUser {
		return fmt.Sprintf("%s%d", turnMarkPrefix, st.userStep)
	}
	prompt := strings.TrimSpace(in.Prompt)
	if prompt == "" {
		return ""
	}
	return promptMarkPrefix + promptSHA(prompt)
}

func drainPendingTriggers(e env.Env, sessionID string) ([]string, []string) {
	if sessionID == "" {
		return nil, nil
	}
	var texts, notes []string
	for {
		entry, ok, err := pending.Dequeue(e.StateDir(), sessionID, pendingTriggerAgent, defaultPendingTTL, e.Now())
		if err != nil {
			notes = append(notes, fmt.Sprintf("trigger queue: %v", err))
			break
		}
		if !ok {
			break
		}
		if entry.Text != "" {
			texts = append(texts, entry.Text)
			notes = append(notes, fmt.Sprintf("delivered triggers %s", strings.Join(entry.Keys, ",")))
		}
	}
	return texts, notes
}

func preInvocation(ctx context.Context, cfg config, e env.Env, in Input) result {
	triggers, triggerNotes := drainPendingTriggers(e, in.SessionID)
	seen, err := openSeen(e, in)
	if err != nil {
		return result{err: err, detail: triggerNotes}
	}
	var seenHas func(string) bool
	if seen != nil {
		seenHas = seen.Has
	}
	steps := scanAntigravitySteps(in.TranscriptPath, seenHas)
	if seen != nil && steps.hasCheckpoint {
		cpMark := fmt.Sprintf("%s%d", compactMarkPrefix, steps.checkpointStep)
		if !seen.Has(cpMark) {
			if err := seen.Reset(); err != nil {
				triggerNotes = append(triggerNotes, fmt.Sprintf("compact reset: %v", err))
			} else if err := seen.Add(cpMark); err != nil {
				triggerNotes = append(triggerNotes, fmt.Sprintf("compact mark: %v", err))
			} else {
				triggerNotes = append(triggerNotes, fmt.Sprintf("reset seen after checkpoint %d", steps.checkpointStep))
			}
		}
	}
	turnMark := antigravityTurnMark(in, steps)
	var r result
	if turnMark != "" && seen != nil && seen.Has(turnMark) {
		r.status = "skip-turn"
	} else {
		r = userPromptSubmit(ctx, cfg, e, in)
		if r.err == nil && seen != nil && turnMark != "" {
			if err := seen.Add(turnMark); err != nil {
				r.note("session state: %v", err)
			}
		}
	}
	r.detail = append(triggerNotes, r.detail...)
	if r.err != nil {
		return r
	}
	if len(triggers) == 0 {
		if r.out != nil {
			r.out.HookEventName = eventNames[PreInvocation]
		}
		return r
	}
	parts := append(triggers, nonEmpty(contextOf(r.out))...)
	combined := strings.Join(parts, "\n\n")
	if r.out == nil {
		r.out = &Output{HookEventName: eventNames[PreInvocation], AdditionalContext: combined}
		r.status = "inject"
	} else {
		r.out.HookEventName = eventNames[PreInvocation]
		r.out.AdditionalContext = combined
	}
	if r.turn == nil {
		r.note("delivered %d chars of queued triggers", utf8.RuneCountInString(combined))
	}
	return r
}

func contextOf(o *Output) string {
	if o == nil {
		return ""
	}
	return o.AdditionalContext
}

func queueAntigravityTriggers(e env.Env, in Input, r *result) {
	if r.out == nil || r.out.PermissionDecision != "" || r.out.AdditionalContext == "" {
		return
	}
	entry := pending.Entry{
		Agent: pendingTriggerAgent,
		Text:  r.out.AdditionalContext,
		Keys:  r.keys,
	}
	if err := pending.Enqueue(e.StateDir(), in.SessionID, entry, e.Now()); err != nil {
		r.note("trigger queue: %v", err)
		r.out = nil
		r.keys = nil
		r.also = nil
		r.turn = nil
		r.status = "none"
	}
}

func antigravityEmpty(event string) string {
	if event == PreToolUse {
		return `{"decision":"allow"}`
	}
	return "{}"
}

func encodeAntigravity(event string, o *Output) (string, error) {
	var v any
	switch event {
	case PreToolUse:
		if o != nil && o.PermissionDecision != "" {
			v = antigravityToolOutput{Decision: o.PermissionDecision, Reason: o.PermissionDecisionReason}
		} else {
			v = antigravityToolOutput{Decision: "allow"}
		}
	default:
		if o != nil && o.AdditionalContext != "" {
			v = antigravityInjectOutput{
				InjectSteps: []antigravityInjectStep{
					{SystemMessage: &antigravitySystemMessage{SystemMessage: o.AdditionalContext}},
				},
			}
		} else {
			return "{}", nil
		}
	}
	var b strings.Builder
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return "", err
	}
	return strings.TrimSpace(b.String()), nil
}
