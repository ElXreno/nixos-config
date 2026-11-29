package cli

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"os"
	"strings"

	"mem/internal/env"
	"mem/internal/recall"
	"mem/internal/store"
)

const topicsUsage = "usage: mem topics list [--json]\n" +
	"       mem topics set --map FILE.tsv [--strict] [--json]\n" +
	"       mem topics auto [--model M] [--k N] [--min-cos F] [--reclassify] [--dry-run] [--json]\n" +
	"       mem topics merge --from OLD --to NEW [--title T] [--dry-run] [--json]\n" +
	"       mem topics title ID TITLE\n" +
	"       mem topics prune [--dry-run] [--json]"

func cmdTopics(e env.Env, args []string) int {
	if len(args) == 0 {
		_, _ = fmt.Fprintln(e.Stderr, topicsUsage)
		return 2
	}
	switch args[0] {
	case "set":
		return topicsSet(e, args[1:])
	case "list":
		return topicsList(e, args[1:])
	case "auto":
		return topicsAuto(e, args[1:])
	case "merge":
		return topicsMerge(e, args[1:])
	case "title":
		return topicsTitle(e, args[1:])
	case "prune":
		return topicsPrune(e, args[1:])
	default:
		_, _ = fmt.Fprintln(e.Stderr, topicsUsage)
		return 2
	}
}

func parseTopicMap(r io.Reader) ([]store.TopicAssign, error) {
	var out []store.TopicAssign
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 0, 64<<10), 1<<20)
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimRight(sc.Text(), "\r")
		if strings.TrimSpace(line) == "" {
			continue
		}
		parts := strings.SplitN(line, "\t", 3)
		if len(parts) != 3 {
			return nil, fmt.Errorf("%w: line %d needs key, topic id and topic title separated by tabs", store.ErrInvalid, n)
		}
		out = append(out, store.TopicAssign{Key: strings.TrimSpace(parts[0]), Topic: strings.TrimSpace(parts[1]), Title: parts[2]})
	}
	return out, sc.Err()
}

func topicsSet(e env.Env, args []string) int {
	f := newFlags(&e, "topics set", "--map FILE.tsv [--strict]", true)
	mapFile := f.String("map", "", "TSV file of key, topic id and topic title per line, - for stdin")
	strict := f.Bool("strict", false, "exit 3 when a key of the map is not in the store (the rest is still applied)")
	pos, code, ok := f.parse(args)
	if !ok {
		return code
	}
	if len(pos) > 0 || *mapFile == "" {
		_, _ = fmt.Fprintln(e.Stderr, "mem topics set: needs --map FILE.tsv and no other arguments")
		return 2
	}
	in := e.Stdin
	if *mapFile != "-" {
		fh, err := os.Open(*mapFile)
		if err != nil {
			return fail(e, err)
		}
		defer func() { _ = fh.Close() }()
		in = fh
	}
	as, err := parseTopicMap(in)
	if err != nil {
		return fail(e, err)
	}
	s, err := openStore(e, false)
	if err != nil {
		return fail(e, err)
	}
	defer func() { _ = s.Close() }()
	res, err := s.SetTopics(context.Background(), as)
	if err != nil {
		return fail(e, err)
	}
	if f.asJSON() {
		if err := printJSON(e.Stdout, res); err != nil {
			return fail(e, err)
		}
	} else {
		_, _ = fmt.Fprintf(e.Stdout, "topics %d, titles changed %d, assigned %d, unchanged %d, unknown keys %d\n",
			res.Topics, res.Titles, res.Assigned, res.Unchanged, len(res.Unknown))
	}
	if len(res.Unknown) > 0 {
		_, _ = fmt.Fprintf(e.Stderr, "mem topics set: not in the store: %s\n", strings.Join(res.Unknown, ", "))
		if *strict {
			return 3
		}
	}
	return 0
}

func topicsList(e env.Env, args []string) int {
	f := newFlags(&e, "topics list", "[--json]", true)
	pos, code, ok := f.parse(args)
	if !ok {
		return code
	}
	if len(pos) > 0 {
		_, _ = fmt.Fprintln(e.Stderr, "mem topics list: unexpected arguments")
		return 2
	}
	s, err := openStore(e, true)
	if err != nil {
		return fail(e, err)
	}
	defer func() { _ = s.Close() }()
	topics, err := s.Topics(context.Background())
	if err != nil {
		return fail(e, err)
	}
	if f.asJSON() {
		if topics == nil {
			topics = []store.TopicInfo{}
		}
		return fail(e, printJSON(e.Stdout, topics))
	}
	for _, t := range topics {
		_, _ = fmt.Fprintf(e.Stdout, "%s\t%d\t%d\t%s\n", t.ID, t.Records, t.Logs, t.Title)
	}
	return 0
}

func topicsAuto(e env.Env, args []string) int {
	f := newFlags(&e, "topics auto", "[--model M] [--k N] [--min-cos F] [--reclassify] [--dry-run] [--json]", true)
	model := f.String("model", e.Getenv("MEM_EMBED_MODEL"), "embedding model id in the store (defaults to MEM_EMBED_MODEL or the stored model)")
	k := f.Int("k", recall.DefaultAutoTopicK, "neighbours that vote on a topic")
	minCos := f.Float64("min-cos", recall.DefaultAutoTopicMinCos, "minimum cosine of a voting neighbour")
	reclassify := f.Bool("reclassify", false, "also reconsider records previously assigned automatically")
	dryRun := f.Bool("dry-run", false, "report assignments without writing")
	pos, code, ok := f.parse(args)
	if !ok {
		return code
	}
	if len(pos) > 0 || *k < 1 || *minCos <= 0 || *minCos > 1 {
		_, _ = fmt.Fprintln(e.Stderr, "mem topics auto: bad arguments")
		return 2
	}
	s, err := openStore(e, *dryRun)
	if err != nil {
		return fail(e, err)
	}
	defer func() { _ = s.Close() }()
	ctx := context.Background()
	m := strings.TrimSpace(*model)
	if m == "" {
		ms, err := s.VectorModels(ctx)
		if err != nil {
			return fail(e, err)
		}
		bestRows := -1
		for _, row := range ms {
			if row.Rows > bestRows {
				m, bestRows = row.Model, row.Rows
			}
		}
	}
	if m == "" {
		_, _ = fmt.Fprintln(e.Stderr, "mem topics auto: no vectors in the store; pass --model or run mem reindex")
		return 1
	}
	res, err := recall.AutoTopics(ctx, s.Unrestricted(), recall.AutoTopicOptions{
		Model: m, K: *k, MinCos: *minCos, Reclassify: *reclassify, DryRun: *dryRun,
	})
	if err != nil {
		return fail(e, err)
	}
	if f.asJSON() {
		if res.Assigned == nil {
			res.Assigned = []recall.TopicPick{}
		}
		return fail(e, printJSON(e.Stdout, res))
	}
	for _, p := range res.Assigned {
		if p.Prev != "" {
			_, _ = fmt.Fprintf(e.Stdout, "%s\t%s -> %s\tcos %.3f\tshare %.2f\n", p.Key, p.Prev, p.Topic, p.Cos, p.Share)
		} else {
			_, _ = fmt.Fprintf(e.Stdout, "%s\t%s\tcos %.3f\tshare %.2f\n", p.Key, p.Topic, p.Cos, p.Share)
		}
	}
	_, _ = fmt.Fprintf(e.Stdout, "assigned %d, unchanged %d, skipped %d\n", len(res.Assigned), res.Unchanged, res.Skipped)
	return 0
}

func topicsMerge(e env.Env, args []string) int {
	f := newFlags(&e, "topics merge", "--from OLD --to NEW [--title T] [--dry-run] [--json]", true)
	from := f.String("from", "", "source topic id to fold and remove")
	to := f.String("to", "", "target topic id")
	title := f.String("title", "", "new title for the target topic")
	dryRun := f.Bool("dry-run", false, "report without writing")
	pos, code, ok := f.parse(args)
	if !ok {
		return code
	}
	if len(pos) > 0 || *from == "" || *to == "" {
		_, _ = fmt.Fprintln(e.Stderr, "mem topics merge: needs --from OLD --to NEW")
		return 2
	}
	s, err := openStore(e, *dryRun)
	if err != nil {
		return fail(e, err)
	}
	defer func() { _ = s.Close() }()
	res, err := s.MergeTopic(context.Background(), *from, *to, *title, *dryRun)
	if err != nil {
		return fail(e, err)
	}
	if f.asJSON() {
		return fail(e, printJSON(e.Stdout, res))
	}
	_, _ = fmt.Fprintf(e.Stdout, "%s -> %s (%d moved): %s\n", res.From, res.To, res.Moved, res.Title)
	return 0
}

func topicsTitle(e env.Env, args []string) int {
	f := newFlags(&e, "topics title", "ID TITLE", false)
	pos, code, ok := f.parse(args)
	if !ok {
		return code
	}
	if len(pos) != 2 {
		_, _ = fmt.Fprintln(e.Stderr, "mem topics title: needs ID TITLE")
		return 2
	}
	s, err := openStore(e, false)
	if err != nil {
		return fail(e, err)
	}
	defer func() { _ = s.Close() }()
	if err := s.RegisterTopic(context.Background(), pos[0], pos[1]); err != nil {
		return fail(e, err)
	}
	_, _ = fmt.Fprintf(e.Stdout, "%s\t%s\n", strings.ToLower(strings.TrimSpace(pos[0])), strings.Join(strings.Fields(pos[1]), " "))
	return 0
}

func topicsPrune(e env.Env, args []string) int {
	f := newFlags(&e, "topics prune", "[--dry-run] [--json]", true)
	dryRun := f.Bool("dry-run", false, "list empty topics without removing them")
	pos, code, ok := f.parse(args)
	if !ok {
		return code
	}
	if len(pos) > 0 {
		_, _ = fmt.Fprintln(e.Stderr, "mem topics prune: unexpected arguments")
		return 2
	}
	s, err := openStore(e, *dryRun)
	if err != nil {
		return fail(e, err)
	}
	defer func() { _ = s.Close() }()
	ids, err := s.PruneTopics(context.Background(), *dryRun)
	if err != nil {
		return fail(e, err)
	}
	if f.asJSON() {
		if ids == nil {
			ids = []string{}
		}
		return fail(e, printJSON(e.Stdout, map[string]any{"pruned": ids}))
	}
	for _, id := range ids {
		_, _ = fmt.Fprintln(e.Stdout, id)
	}
	_, _ = fmt.Fprintf(e.Stdout, "pruned %d\n", len(ids))
	return 0
}

func cmdRescope(e env.Env, args []string) int {
	f := newFlags(&e, "rescope", "--from SCOPE --to SCOPE [--dry-run] [--json]", true)
	from := f.String("from", "", "existing scope to replace")
	to := f.String("to", "", "replacement scope")
	dryRun := f.Bool("dry-run", false, "report without writing")
	pos, code, ok := f.parse(args)
	if !ok {
		return code
	}
	if len(pos) > 0 || *from == "" || *to == "" {
		_, _ = fmt.Fprintln(e.Stderr, "mem rescope: needs --from SCOPE --to SCOPE")
		return 2
	}
	s, err := openStore(e, *dryRun)
	if err != nil {
		return fail(e, err)
	}
	defer func() { _ = s.Close() }()
	res, err := s.Rescope(context.Background(), *from, *to, *dryRun)
	if err != nil {
		return fail(e, err)
	}
	if f.asJSON() {
		return fail(e, printJSON(e.Stdout, res))
	}
	_, _ = fmt.Fprintf(e.Stdout, "%s -> %s (%d moved)\n", res.From, res.To, res.Moved)
	return 0
}
