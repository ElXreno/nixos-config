package recall

import (
	"context"
	"math"
	"os"
	"path/filepath"
	"sort"
	"testing"
	"time"

	"mem/internal/store"
)

func autoTopicStore(t *testing.T) (*store.Store, context.Context) {
	t.Helper()
	ctx := context.Background()
	s, err := store.Open(ctx, filepath.Join(t.TempDir(), "mem.db"), store.Options{Now: func() time.Time { return time.Date(2026, 11, 8, 12, 0, 0, 0, time.UTC) }})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.Close() })
	return s, ctx
}

type autoRec struct {
	key, project, topic string
	vec                 []float32
}

func seedAuto(t *testing.T, s *store.Store, ctx context.Context, recs []autoRec) {
	t.Helper()
	var rs []store.Record
	for _, r := range recs {
		rs = append(rs, store.Record{Key: r.key, Kind: store.Fact, Scopes: []string{"project:" + r.project}, Title: "T " + r.key, Body: "body of " + r.key})
	}
	if _, err := s.Upsert(ctx, rs, nil, "seed"); err != nil {
		t.Fatal(err)
	}
	var as []store.TopicAssign
	for _, r := range recs {
		if r.topic != "" {
			as = append(as, store.TopicAssign{Key: r.key, Topic: r.topic, Title: "Topic " + r.topic})
		}
	}
	if _, err := s.SetTopics(ctx, as); err != nil {
		t.Fatal(err)
	}
	var rows []store.VecRow
	for _, r := range recs {
		got, err := s.Get(ctx, r.key)
		if err != nil {
			t.Fatal(err)
		}
		rows = append(rows, store.VecRow{Key: r.key, Vec: r.vec, TextSHA: store.TextSHA(store.DocText("", got))})
	}
	if _, _, err := s.PutVectors(ctx, "m", "", rows); err != nil {
		t.Fatal(err)
	}
}

func topicOf(t *testing.T, s *store.Store, ctx context.Context, key string) string {
	t.Helper()
	r, err := s.Get(ctx, key)
	if err != nil {
		t.Fatal(err)
	}
	return r.Topic()
}

func TestAutoTopicsVotesNearestAndSkipsFarOnes(t *testing.T) {
	s, ctx := autoTopicStore(t)
	seedAuto(t, s, ctx, []autoRec{
		{"a1", "p", "alpha", []float32{1, 0, 0}},
		{"a2", "p", "alpha", []float32{.9, .1, 0}},
		{"a3", "p", "alpha", []float32{.95, 0, .05}},
		{"b1", "p", "beta", []float32{0, 1, 0}},
		{"b2", "p", "beta", []float32{.1, .9, 0}},
		{"new-near-alpha", "p", "", []float32{.97, .05, 0}},
		{"new-far", "p", "", []float32{0, 0, 1}},
	})
	res, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 3, MinCos: .45})
	if err != nil {
		t.Fatal(err)
	}
	if got := topicOf(t, s, ctx, "new-near-alpha"); got != "alpha" {
		t.Errorf("new-near-alpha got topic %q, want alpha", got)
	}
	if got := topicOf(t, s, ctx, "new-far"); got != "" {
		t.Errorf("new-far got topic %q, want none below the cosine floor", got)
	}
	if len(res.Assigned) != 1 || res.Skipped != 1 {
		t.Errorf("assigned %v skipped %d, want one assignment and one skip", res.Assigned, res.Skipped)
	}
	if topicOf(t, s, ctx, "a1") != "alpha" || topicOf(t, s, ctx, "b1") != "beta" {
		t.Error("existing topics changed")
	}
	again, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 3, MinCos: .45})
	if err != nil {
		t.Fatal(err)
	}
	if len(again.Assigned) != 0 {
		t.Errorf("second run assigned %v, want nothing new", again.Assigned)
	}
}

func TestAutoTopicsPrefersTheRecordsOwnProject(t *testing.T) {
	s, ctx := autoTopicStore(t)
	seedAuto(t, s, ctx, []autoRec{
		{"o1", "other", "foreign", []float32{1, 0}},
		{"o2", "other", "foreign", []float32{1, 0}},
		{"o3", "other", "foreign", []float32{1, 0}},
		{"m1", "mine", "home", []float32{.8, .6}},
		{"m2", "mine", "home", []float32{.8, .6}},
		{"m3", "mine", "home", []float32{.8, .6}},
		{"fresh", "mine", "", []float32{1, 0}},
	})
	if _, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 3, MinCos: .45}); err != nil {
		t.Fatal(err)
	}
	if got := topicOf(t, s, ctx, "fresh"); got != "home" {
		t.Errorf("fresh got topic %q, want home from its own project", got)
	}
}

func TestAutoTopicsDoNotVoteForLaterOnes(t *testing.T) {
	s, ctx := autoTopicStore(t)
	seedAuto(t, s, ctx, []autoRec{
		{"o1", "other", "right", []float32{1, 0}},
		{"o2", "other", "right", []float32{1, 0}},
		{"o3", "other", "right", []float32{1, 0}},
		{"m1", "mine", "sink", []float32{0, 1}},
		{"m2", "mine", "", []float32{.1, .99}},
		{"m2b", "mine", "", []float32{.1, .99}},
		{"m2c", "mine", "", []float32{.1, .99}},
	})
	if _, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 3, MinCos: .45}); err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{"m2", "m2b", "m2c"} {
		if got := topicOf(t, s, ctx, k); got != "sink" {
			t.Fatalf("%s got topic %q, want sink", k, got)
		}
	}
	for _, k := range []string{"m3", "m4", "m5"} {
		if _, err := s.Upsert(ctx, []store.Record{{Key: k, Kind: store.Fact, Scopes: []string{"project:mine"}, Title: "T " + k, Body: "body of " + k}}, nil, "seed"); err != nil {
			t.Fatal(err)
		}
		got, err := s.Get(ctx, k)
		if err != nil {
			t.Fatal(err)
		}
		if _, _, err := s.PutVectors(ctx, "m", "", []store.VecRow{{Key: k, Vec: []float32{.8, .6}, TextSHA: store.TextSHA(store.DocText("", got))}}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 3, MinCos: .45}); err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{"m3", "m4", "m5"} {
		if got := topicOf(t, s, ctx, k); got != "right" {
			t.Errorf("%s got topic %q, want right: the automatic sink topic of m2 must not vote", k, got)
		}
	}
	if _, err := s.SetTopics(ctx, []store.TopicAssign{{Key: "m2", Topic: "sink", Title: "Topic sink"}}); err != nil {
		t.Fatal(err)
	}
	auto, err := s.AutoTopicKeys(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if auto["m2"] || !auto["m3"] {
		t.Errorf("auto keys %v: a manual set must clear the mark, automatic ones keep it", auto)
	}
}

func TestAutoTopicsSkipsExcludedAndLogChunks(t *testing.T) {
	s, ctx := autoTopicStore(t)
	var rs []store.Record
	var as []store.TopicAssign
	add := func(key string, kind store.Kind, topic string) {
		rs = append(rs, store.Record{Key: key, Kind: kind, Scopes: []string{"project:p"}, Title: "T " + key, Body: "body " + key})
		if topic != "" {
			as = append(as, store.TopicAssign{Key: key, Topic: topic, Title: "Topic " + topic})
		}
	}
	for i := 0; i < 6; i++ {
		add("arch-log#"+string(rune('1'+i)), store.Log, "archive")
		add("misc-rec-"+string(rune('a'+i)), store.Fact, "misc")
		add("stand-rec-"+string(rune('a'+i)), store.Rule, store.StandingTopic)
		add("noise-log#"+string(rune('1'+i)), store.Log, "beta")
	}
	add("real-a1", store.Fact, "alpha")
	add("real-a2", store.Fact, "alpha")
	add("fresh", store.Fact, "")
	if _, err := s.Upsert(ctx, rs, nil, "seed"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SetTopics(ctx, as); err != nil {
		t.Fatal(err)
	}
	var rows []store.VecRow
	for _, r := range rs {
		got, err := s.Get(ctx, r.Key)
		if err != nil {
			t.Fatal(err)
		}
		v := []float32{1, 0}
		if r.Key == "real-a1" || r.Key == "real-a2" {
			v = []float32{.8, .6}
		}
		rows = append(rows, store.VecRow{Key: r.Key, Vec: v, TextSHA: store.TextSHA(store.DocText("", got))})
	}
	if _, _, err := s.PutVectors(ctx, "m", "", rows); err != nil {
		t.Fatal(err)
	}
	res, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 7, MinCos: .45})
	if err != nil {
		t.Fatal(err)
	}
	if got := topicOf(t, s, ctx, "fresh"); got != "alpha" {
		t.Fatalf("fresh got %q, want alpha (res=%+v)", got, res)
	}
}

func TestAutoTopicsMinCosFiltersAllVoters(t *testing.T) {
	s, ctx := autoTopicStore(t)
	seedAuto(t, s, ctx, []autoRec{
		{"strong", "p", "alpha", []float32{.85, .52, 0}},
		{"weak1", "p", "beta", []float32{.3, .95, 0}},
		{"weak2", "p", "beta", []float32{.3, .95, 0}},
		{"weak3", "p", "beta", []float32{.3, .95, 0}},
		{"weak4", "p", "beta", []float32{.3, .95, 0}},
		{"weak5", "p", "beta", []float32{.3, .95, 0}},
		{"weak6", "p", "beta", []float32{.3, .95, 0}},
		{"q", "p", "", []float32{1, 0, 0}},
	})
	if _, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 7, MinCos: .45}); err != nil {
		t.Fatal(err)
	}
	if got := topicOf(t, s, ctx, "q"); got != "alpha" {
		t.Fatalf("q got %q, want alpha: weak neighbours below MinCos must not outvote strong", got)
	}
}

func TestAutoTopicsReclassifyAndDryRun(t *testing.T) {
	s, ctx := autoTopicStore(t)
	seedAuto(t, s, ctx, []autoRec{
		{"a1", "p", "alpha", []float32{1, 0}},
		{"a2", "p", "alpha", []float32{.98, .2}},
		{"b1", "p", "beta", []float32{0, 1}},
		{"b2", "p", "beta", []float32{.2, .98}},
		{"auto-wrong", "p", "", []float32{1, 0}},
	})
	if _, err := s.SetAutoTopics(ctx, []store.TopicAssign{{Key: "auto-wrong", Topic: "beta", Title: "Topic beta"}}); err != nil {
		t.Fatal(err)
	}
	dry, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 3, MinCos: .45, Reclassify: true, DryRun: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(dry.Assigned) != 1 || dry.Assigned[0].Prev != "beta" || dry.Assigned[0].Topic != "alpha" {
		t.Fatalf("dry = %+v", dry)
	}
	if got := topicOf(t, s, ctx, "auto-wrong"); got != "beta" {
		t.Fatalf("dry run modified store: %q", got)
	}
	real, err := AutoTopics(ctx, s, AutoTopicOptions{Model: "m", K: 3, MinCos: .45, Reclassify: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(real.Assigned) != 1 || topicOf(t, s, ctx, "auto-wrong") != "alpha" {
		t.Fatalf("reclassify failed: %+v, topic=%q", real, topicOf(t, s, ctx, "auto-wrong"))
	}
}

func TestAutoTopicsQualityRealDB(t *testing.T) {
	path := os.Getenv("MEM_EVAL_DB")
	if path == "" {
		t.Skip("set MEM_EVAL_DB to evaluate AutoTopics on a real database")
	}
	ctx := context.Background()
	s, err := store.Open(ctx, path, store.Options{ReadOnly: true})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = s.Close() }()
	models, err := s.VectorModels(ctx)
	if err != nil || len(models) == 0 {
		t.Fatalf("models: %v %v", models, err)
	}
	model := models[0].Model
	recs, err := s.List(ctx, store.Filter{})
	if err != nil {
		t.Fatal(err)
	}
	auto, err := s.AutoTopicKeys(ctx)
	if err != nil {
		t.Fatal(err)
	}
	topics, err := s.Topics(ctx)
	if err != nil {
		t.Fatal(err)
	}
	titles := map[string]string{}
	for _, tp := range topics {
		titles[tp.ID] = tp.Title
	}
	byKey := map[string]store.Record{}
	for _, r := range recs {
		byKey[r.Key] = r
	}
	excl := excludedMap(nil)
	var allVecs, cleanVecs []topicVec
	var buf []float32
	err = s.ScanVectors(ctx, model, store.Query{}, func(v store.VecScan) error {
		r, ok := byKey[v.Key]
		if !ok || r.Topic() == "" || auto[r.Key] {
			return nil
		}
		if _, ok := titles[r.Topic()]; !ok {
			return nil
		}
		buf = store.DecodeVec(v.Blob, buf[:0])
		tv := topicVec{key: r.Key, topic: r.Topic(), projects: prefScopes(r.Scopes, "project:"), hosts: prefScopes(r.Scopes, "host:"), isLog: r.Kind == store.Log, v: normTopicVec(buf)}
		allVecs = append(allVecs, tv)
		if !tv.isLog && !excl[tv.topic] {
			cleanVecs = append(cleanVecs, tv)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}

	legacyClassify := func(q topicVec) string {
		var shared, all []scored
		for _, c := range allVecs {
			if c.key == q.key {
				continue
			}
			var dot float64
			for i := range q.v {
				dot += float64(q.v[i]) * float64(c.v[i])
			}
			sc := scored{topic: c.topic, raw: dot, eff: dot}
			all = append(all, sc)
			if sharesAny(q.projects, c.projects) {
				shared = append(shared, sc)
			}
		}
		pool := all
		if len(shared) >= autoTopicMinShared {
			pool = shared
		}
		sort.Slice(pool, func(i, j int) bool { return pool[i].raw > pool[j].raw })
		if len(pool) == 0 || pool[0].raw < DefaultAutoTopicMinCos {
			return ""
		}
		sum := map[string]float64{}
		for _, c := range pool[:min(DefaultAutoTopicK, len(pool))] {
			sum[c.topic] += c.raw
		}
		best, bs := "", math.Inf(-1)
		for tp, sc := range sum {
			if sc > bs || (sc == bs && tp < best) {
				best, bs = tp, sc
			}
		}
		return best
	}

	narrow := narrowProjects(cleanVecs)
	adj := loadLinkAdjacency(ctx, s)
	var oldOK, oldAss, oldSink, newOK, newAss int
	conf := map[string]int{}
	for _, q := range cleanVecs {
		if p := legacyClassify(q); p != "" {
			oldAss++
			if p == q.topic {
				oldOK++
			}
			if excl[p] {
				oldSink++
			}
		}
		if p, _, _ := classifyVec(q, cleanVecs, narrow, adj[q.key], DefaultAutoTopicK, DefaultAutoTopicMinCos); p != "" {
			newAss++
			if p == q.topic {
				newOK++
			} else {
				conf[q.topic+" -> "+p]++
			}
		}
	}
	t.Logf("LOO on %d clean manual records (total corpus %d vecs):", len(cleanVecs), len(allVecs))
	t.Logf("  OLD: assigned %d/%d (%.1f%%), accuracy %.1f%% (%d/%d), leaked-to-sink %d (%.1f%%)",
		oldAss, len(cleanVecs), 100*float64(oldAss)/float64(len(cleanVecs)),
		100*float64(oldOK)/float64(max(oldAss, 1)), oldOK, oldAss, oldSink, 100*float64(oldSink)/float64(max(oldAss, 1)))
	t.Logf("  NEW: assigned %d/%d (%.1f%%), accuracy %.1f%% (%d/%d), leaked-to-sink 0",
		newAss, len(cleanVecs), 100*float64(newAss)/float64(len(cleanVecs)),
		100*float64(newOK)/float64(max(newAss, 1)), newOK, newAss)
	type pair struct {
		k string
		n int
	}
	var pairs []pair
	for k, n := range conf {
		pairs = append(pairs, pair{k, n})
	}
	sort.Slice(pairs, func(i, j int) bool { return pairs[i].n > pairs[j].n })
	for i := 0; i < min(15, len(pairs)); i++ {
		t.Logf("  conf %2d: %s", pairs[i].n, pairs[i].k)
	}
}

func sharesAny(a, b []string) bool {
	for _, x := range a {
		for _, y := range b {
			if x == y {
				return true
			}
		}
	}
	return false
}
