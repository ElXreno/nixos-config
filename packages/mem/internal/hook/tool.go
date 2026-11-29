package hook

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"mem/internal/env"
	"mem/internal/recall"
	"mem/internal/session"
	"mem/internal/statefile"
	"mem/internal/store"
)

var writeTools = map[string]bool{
	"Write":                      true,
	"Edit":                       true,
	"MultiEdit":                  true,
	"NotebookEdit":               true,
	"write_file":                 true,
	"edit_file":                  true,
	"write_to_file":              true,
	"replace_file_content":       true,
	"multi_replace_file_content": true,
}

var subjectFields = []string{
	"command", "file_path", "notebook_path", "path", "url",
	"CommandLine", "Path", "TargetFile", "AbsolutePath", "Url", "DirectoryPath", "SearchPath", "SearchDirectory", "Query", "query",
}

func inputFields(raw json.RawMessage) map[string]json.RawMessage {
	var fields map[string]json.RawMessage
	if json.Unmarshal(raw, &fields) != nil {
		return nil
	}
	return fields
}

func field(fields map[string]json.RawMessage, keys ...string) string {
	for _, k := range keys {
		var s string
		if json.Unmarshal(fields[k], &s) == nil && s != "" {
			return s
		}
	}
	return ""
}

func subject(in Input) string {
	fields := inputFields(in.ToolInput)
	if s := field(fields, subjectFields...); s != "" {
		return s
	}
	var b bytes.Buffer
	if json.Compact(&b, in.ToolInput) == nil {
		return b.String()
	}
	return string(in.ToolInput)
}

func preToolUseTriggers(ctx context.Context, cfg config, e env.Env, in Input) result {
	var r result
	now := e.Now()
	if writeTools[in.ToolName] {
		target := field(inputFields(in.ToolInput), "file_path", "notebook_path", "Path", "TargetFile")
		if dir, ok := protectedBy(e, cwdOf(e, in), target); ok {
			where := fmt.Sprintf("%s is inside %s, which only the memory store writes.", target, dir)
			if dir == filepath.Clean(expandHome(e, e.CorePath())) {
				where = fmt.Sprintf("%s is generated from the memory store by `mem core`.", target)
			}
			r.out = &Output{
				HookEventName:      eventNames[PreToolUse],
				PermissionDecision: "deny",
				PermissionDecisionReason: where + " Records change through `mem put` " +
					"(`mem put --help` lists the flags; `mem get KEY` and `mem search QUERY` read them).",
			}
			r.status = "deny"
			r.note("tool %s", in.ToolName)
			return r
		}
	}
	s, ok, err := openStore(ctx, e, false)
	if err != nil {
		r.err = err
		return r
	}
	if !ok {
		return r
	}
	defer func() { _ = s.Close() }()
	subj := subject(in)
	loc := here(e, in, cfg)
	hits, err := matchTriggers(ctx, s, in, subj, loc)
	if err != nil {
		r.err = err
		return r
	}
	if len(hits) == 0 {
		return r
	}
	seen, err := openSeen(e, in)
	if err != nil {
		r.err = err
		return r
	}
	once, err := triggerSet(e, in, cfg, seen)
	if err != nil {
		r.err = err
		return r
	}
	var pick []store.Record
	for _, h := range hits {
		if seen != nil && seen.Has(h.Record.Key) || once != nil && once.Has(triggerMark+h.Record.Key) {
			continue
		}
		pick = append(pick, h.Record)
	}
	if len(pick) == 0 {
		return r
	}
	sortTriggerRecords(pick, loc.Host, subj)
	header := "Agent memory: records whose trigger matches this " + in.ToolName + " call.\n"
	if cfg.isAntigravity() {
		header = "Agent memory: records triggered by the previous " + in.ToolName + " call (apply to follow-up calls).\n"
	}
	p := recall.Pack(header, pick, subj, cfg.maxChars)
	var overflowPtrs recall.Packed
	if len(p.Dropped) > 0 {
		var overflow []store.Record
		for _, rec := range pick[len(p.Keys):] {
			if seen != nil && seen.Has(pointerMark+rec.Key) {
				continue
			}
			overflow = append(overflow, rec)
		}
		if len(overflow) > 0 {
			p, overflowPtrs = packWithPointerReserve(header, pick[:len(p.Keys)], overflow, subj, cfg.maxChars)
		}
	}
	overflowText := strings.Replace(overflowPtrs.Text, recall.PointerHeader, triggerOverflowHeader, 1)
	ctxText := strings.Join(nonEmpty(p.Text, overflowText), "\n")
	keys := p.Keys
	dropped := overflowPtrs.Dropped
	if len(p.Dropped) > 0 && len(overflowPtrs.Keys) == 0 && len(overflowPtrs.Dropped) == 0 {
		dropped = p.Dropped
	}
	if len(dropped) > 0 {
		r.note("over %d chars, left out %s", cfg.maxChars, strings.Join(dropped, ","))
	}
	if ctxText == "" {
		return r
	}
	r.out = &Output{HookEventName: eventNames[PreToolUse], AdditionalContext: ctxText}
	r.seen = seen
	r.keys = append(slices.Clone(keys), prefixKeys(pointerMark, overflowPtrs.Keys)...)
	if once != nil && len(keys) > 0 {
		r.also = &marks{seen: once}
		for _, k := range keys {
			r.also.keys = append(r.also.keys, triggerMark+k)
		}
	}
	r.status = "inject"
	r.note("tool %s keys %s chars %d", in.ToolName, strings.Join(keys, ","), utf8.RuneCountInString(ctxText))
	if len(overflowPtrs.Keys) > 0 {
		r.note("overflow pointers %s", strings.Join(overflowPtrs.Keys, ","))
	}
	r.turn = &statefile.Turn{
		Time: now.UTC().Format(time.RFC3339), Event: statefile.EventTool, Session: in.SessionID, Agent: in.AgentID,
		Tool: clip(in.ToolName, maxToolName), Keys: slices.Clone(keys), Chars: utf8.RuneCountInString(ctxText),
		Input: toolPreview(in), Fired: firedOf(hits, keys),
	}
	return r
}

const (
	triggerMark           = "~trig:"
	triggerOnceSession    = "session"
	triggerOnceAgent      = "agent"
	triggerOverflowHeader = "Agent memory: more triggers, not loaded (`mem get KEY` prints one).\n"
)

func prefixKeys(prefix string, keys []string) []string {
	if len(keys) == 0 {
		return nil
	}
	out := make([]string, len(keys))
	for i, k := range keys {
		out[i] = prefix + k
	}
	return out
}

func isWordChar(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsDigit(r)
}

func containsWordFold(haystack, needle string) bool {
	if needle == "" {
		return false
	}
	h := []rune(strings.ToLower(haystack))
	n := []rune(strings.ToLower(needle))
	if len(n) > len(h) {
		return false
	}
	for i := 0; i <= len(h)-len(n); i++ {
		if !slices.Equal(h[i:i+len(n)], n) {
			continue
		}
		leftOK := i == 0 || !isWordChar(h[i-1])
		rightOK := i+len(n) == len(h) || !isWordChar(h[i+len(n)])
		if leftOK && rightOK {
			return true
		}
	}
	return false
}

func isForeignHostRecord(r store.Record, hostScope, subj string) bool {
	if slices.Contains(r.Scopes, store.GlobalScope) {
		return false
	}
	hasHost := false
	for _, sc := range r.Scopes {
		name, ok := strings.CutPrefix(sc, "host:")
		if !ok {
			continue
		}
		hasHost = true
		if hostScope != "" && strings.EqualFold(sc, hostScope) {
			return false
		}
		if containsWordFold(subj, name) {
			return false
		}
	}
	return hasHost
}

func triggerPriority(r store.Record, hostScope, subj string) int {
	p := 0
	if isForeignHostRecord(r, hostScope, subj) {
		p += 2
	}
	if r.Kind != store.Rule {
		p++
	}
	return p
}

func sortTriggerRecords(recs []store.Record, hostScope, subj string) {
	slices.SortStableFunc(recs, func(a, b store.Record) int {
		pa, pb := triggerPriority(a, hostScope, subj), triggerPriority(b, hostScope, subj)
		switch {
		case pa < pb:
			return -1
		case pa > pb:
			return 1
		}
		return 0
	})
}

type marks struct {
	seen *session.Seen
	keys []string
}

func triggerSet(e env.Env, in Input, cfg config, seen *session.Seen) (*session.Seen, error) {
	if seen == nil || cfg.triggerOnce == triggerOnceAgent || in.AgentID == "" {
		return seen, nil
	}
	return session.Open(e.StateDir(), in.SessionID)
}

func expandHome(e env.Env, p string) string {
	if p == "~" {
		return e.Home()
	}
	if rest, ok := strings.CutPrefix(p, "~/"); ok {
		return filepath.Join(e.Home(), rest)
	}
	return p
}

func absPath(e env.Env, cwd, p string) string {
	p = expandHome(e, p)
	if !filepath.IsAbs(p) {
		if cwd == "" {
			return ""
		}
		p = filepath.Join(cwd, p)
	}
	return filepath.Clean(p)
}

func hasMeta(p string) bool {
	return strings.ContainsAny(p, "*?[")
}

const maxLinks = 40

func resolveExisting(p string) string {
	return resolveLinks(p, 0)
}

func resolveLinks(p string, depth int) string {
	rest := ""
	for d := p; ; d = filepath.Dir(d) {
		if real, err := filepath.EvalSymlinks(d); err == nil {
			return filepath.Join(real, rest)
		}
		if fi, err := os.Lstat(d); err == nil && fi.Mode()&os.ModeSymlink != 0 && depth < maxLinks {
			if target, err := os.Readlink(d); err == nil {
				if !filepath.IsAbs(target) {
					dir := filepath.Dir(d)
					if real, err := filepath.EvalSymlinks(dir); err == nil {
						dir = real
					}
					target = filepath.Join(dir, target)
				}
				return resolveLinks(filepath.Join(target, rest), depth+1)
			}
		}
		parent := filepath.Dir(d)
		if parent == d {
			return p
		}
		rest = filepath.Join(filepath.Base(d), rest)
	}
}

func patternVariants(pattern string) []string {
	out := []string{pattern}
	parts := strings.Split(pattern, string(filepath.Separator))
	static := len(parts)
	for i, part := range parts {
		if hasMeta(part) {
			static = i
			break
		}
	}
	prefix := strings.Join(parts[:static], string(filepath.Separator))
	if prefix == "" {
		return out
	}
	real, err := filepath.EvalSymlinks(prefix)
	if err != nil || real == prefix {
		return out
	}
	return append(out, filepath.Join(append([]string{real}, parts[static:]...)...))
}

func within(path, pattern string) bool {
	if pattern == string(filepath.Separator) {
		return true
	}
	if !hasMeta(pattern) {
		return path == pattern || strings.HasPrefix(path, pattern+string(filepath.Separator))
	}
	n := strings.Count(pattern, string(filepath.Separator))
	parts := strings.Split(path, string(filepath.Separator))
	if len(parts) <= n {
		return false
	}
	ok, err := filepath.Match(pattern, strings.Join(parts[:n+1], string(filepath.Separator)))
	return err == nil && ok
}

func protectedBy(e env.Env, cwd, target string) (string, bool) {
	if target == "" {
		return "", false
	}
	p := absPath(e, cwd, target)
	if p == "" {
		return "", false
	}
	paths := []string{p}
	if real := resolveExisting(p); real != p {
		paths = append(paths, real)
	}
	for _, dir := range e.ProtectedDirs() {
		pattern := expandHome(e, dir)
		if !filepath.IsAbs(pattern) {
			continue
		}
		pattern = filepath.Clean(pattern)
		for _, v := range patternVariants(pattern) {
			for _, c := range paths {
				if within(c, v) {
					return pattern, true
				}
			}
		}
	}
	return "", false
}
