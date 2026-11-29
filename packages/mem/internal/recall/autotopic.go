package recall

import (
	"context"
	"math"
	"sort"
	"strings"

	"mem/internal/store"
)

const (
	DefaultAutoTopicK      = 7
	DefaultAutoTopicMinCos = 0.45
	autoTopicMinShared     = 3
	autoTopicMaxProjSpread = 4
	autoTopicProjDrop      = 0.22
	autoTopicMinShare      = 0.45
	autoTopicHighCos       = 0.65
	autoTopicTemp          = 16.0
	autoTopicHostBoost     = 0.03
	autoTopicLinkBoost     = 0.12
)

var DefaultAutoTopicExclude = []string{"archive", "misc", store.StandingTopic, "ledger"}

type AutoTopicOptions struct {
	Model      string
	K          int
	MinCos     float64
	Exclude    []string
	Reclassify bool
	DryRun     bool
}

type TopicPick struct {
	Key   string  `json:"key"`
	Prev  string  `json:"prev,omitempty"`
	Topic string  `json:"topic"`
	Cos   float64 `json:"cos"`
	Share float64 `json:"share,omitempty"`
}

type AutoTopicResult struct {
	Assigned  []TopicPick `json:"assigned"`
	Unchanged int         `json:"unchanged,omitempty"`
	Skipped   int         `json:"skipped"`
}

type topicVec struct {
	key      string
	topic    string
	projects []string
	hosts    []string
	isLog    bool
	v        []float32
}

func normTopicVec(v []float32) []float32 {
	var n float64
	for _, x := range v {
		n += float64(x) * float64(x)
	}
	if n == 0 {
		return v
	}
	n = math.Sqrt(n)
	out := make([]float32, len(v))
	for i, x := range v {
		out[i] = float32(float64(x) / n)
	}
	return out
}

func prefScopes(scopes []string, prefix string) []string {
	var out []string
	for _, s := range scopes {
		if strings.HasPrefix(s, prefix) {
			out = append(out, s)
		}
	}
	return out
}

func sharesAnyScope(a, b []string) bool {
	for _, x := range a {
		for _, y := range b {
			if x == y {
				return true
			}
		}
	}
	return false
}

func sharesNarrowProject(a, b []string, narrow map[string]bool) bool {
	for _, x := range a {
		if !narrow[x] {
			continue
		}
		for _, y := range b {
			if x == y {
				return true
			}
		}
	}
	return false
}

func baseLogKey(key string) string {
	if i := strings.LastIndexByte(key, '#'); i > 0 {
		return key[:i]
	}
	return key
}

type scored struct {
	topic string
	raw   float64
	eff   float64
}

func voteWeighted(pool []scored, k int, minCos float64) (string, float64, float64) {
	var top []scored
	for _, c := range pool {
		if c.raw < minCos {
			continue
		}
		top = append(top, c)
		if len(top) >= k {
			break
		}
	}
	if len(top) == 0 {
		return "", 0, 0
	}
	ref := top[0].eff
	sum := map[string]float64{}
	var total float64
	for _, c := range top {
		w := math.Exp(autoTopicTemp * (c.eff - ref))
		sum[c.topic] += w
		total += w
	}
	best, bestSum := "", math.Inf(-1)
	for t, s := range sum {
		if s > bestSum || (s == bestSum && t < best) {
			best, bestSum = t, s
		}
	}
	share := bestSum / total
	if top[0].raw < autoTopicHighCos && share < autoTopicMinShare {
		return "", 0, share
	}
	for _, c := range top {
		if c.topic == best {
			return best, c.raw, share
		}
	}
	return best, 0, share
}

func classifyVec(q topicVec, with []topicVec, narrow map[string]bool, nbrs map[string]bool, k int, minCos float64) (string, float64, float64) {
	var shared, all []scored
	for _, c := range with {
		if c.key == q.key {
			continue
		}
		var dot float64
		for i := range q.v {
			if i < len(c.v) {
				dot += float64(q.v[i]) * float64(c.v[i])
			}
		}
		eff := dot
		if len(q.hosts) > 0 && sharesAnyScope(q.hosts, c.hosts) {
			eff += autoTopicHostBoost
		}
		if nbrs != nil && nbrs[c.key] {
			eff += autoTopicLinkBoost
		}
		sc := scored{topic: c.topic, raw: dot, eff: eff}
		all = append(all, sc)
		if sharesNarrowProject(q.projects, c.projects, narrow) {
			shared = append(shared, sc)
		}
	}
	if len(all) == 0 {
		return "", 0, 0
	}
	sort.Slice(all, func(i, j int) bool { return all[i].eff > all[j].eff })
	pool := all
	if len(shared) >= autoTopicMinShared {
		sort.Slice(shared, func(i, j int) bool { return shared[i].eff > shared[j].eff })
		if shared[0].raw >= minCos && shared[0].eff >= all[0].eff-autoTopicProjDrop {
			pool = shared
		}
	}
	return voteWeighted(pool, k, minCos)
}

func narrowProjects(with []topicVec) map[string]bool {
	topicsByProj := map[string]map[string]bool{}
	countByProj := map[string]int{}
	for _, c := range with {
		for _, p := range c.projects {
			countByProj[p]++
			m := topicsByProj[p]
			if m == nil {
				m = map[string]bool{}
				topicsByProj[p] = m
			}
			m[c.topic] = true
		}
	}
	out := map[string]bool{}
	for p, m := range topicsByProj {
		if len(m) <= autoTopicMaxProjSpread || countByProj[p]*5 < len(with)*2 {
			out[p] = true
		}
	}
	return out
}

func excludedMap(list []string) map[string]bool {
	if list == nil {
		list = DefaultAutoTopicExclude
	}
	out := make(map[string]bool, len(list))
	for _, id := range list {
		id = strings.ToLower(strings.TrimSpace(id))
		if id != "" {
			out[id] = true
		}
	}
	return out
}

func loadLinkAdjacency(ctx context.Context, s *store.Store) map[string]map[string]bool {
	rows, err := s.DB().QueryContext(ctx, `SELECT src, dst FROM links`)
	if err != nil {
		return nil
	}
	defer func() { _ = rows.Close() }()
	adj := map[string]map[string]bool{}
	add := func(a, b string) {
		if a == b || a == "" || b == "" {
			return
		}
		m := adj[a]
		if m == nil {
			m = map[string]bool{}
			adj[a] = m
		}
		m[b] = true
	}
	for rows.Next() {
		var src, dst string
		if rows.Scan(&src, &dst) != nil {
			continue
		}
		add(src, dst)
		add(dst, src)
	}
	return adj
}

func AutoTopics(ctx context.Context, s *store.Store, o AutoTopicOptions) (AutoTopicResult, error) {
	var res AutoTopicResult
	if o.K < 1 {
		o.K = DefaultAutoTopicK
	}
	if o.MinCos <= 0 {
		o.MinCos = DefaultAutoTopicMinCos
	}
	recs, err := s.List(ctx, store.Filter{})
	if err != nil {
		return res, err
	}
	auto, err := s.AutoTopicKeys(ctx)
	if err != nil {
		return res, err
	}
	byKey := make(map[string]store.Record, len(recs))
	candidates := 0
	for _, r := range recs {
		byKey[r.Key] = r
		if r.Topic() == "" || (o.Reclassify && auto[r.Key]) {
			candidates++
		}
	}
	if candidates == 0 {
		return res, nil
	}
	topics, err := s.Topics(ctx)
	if err != nil {
		return res, err
	}
	titles := make(map[string]string, len(topics))
	for _, t := range topics {
		titles[t.ID] = t.Title
	}
	excl := excludedMap(o.Exclude)
	var with, without []topicVec
	var buf []float32
	err = s.ScanVectors(ctx, o.Model, store.Query{}, func(v store.VecScan) error {
		r, ok := byKey[v.Key]
		if !ok {
			return nil
		}
		buf = store.DecodeVec(v.Blob, buf[:0])
		tv := topicVec{
			key:      r.Key,
			topic:    r.Topic(),
			projects: prefScopes(r.Scopes, "project:"),
			hosts:    prefScopes(r.Scopes, "host:"),
			isLog:    r.Kind == store.Log,
			v:        normTopicVec(buf),
		}
		if tv.topic == "" || (o.Reclassify && auto[tv.key]) {
			without = append(without, tv)
		} else if !tv.isLog && !auto[tv.key] && !excl[tv.topic] {
			if _, ok := titles[tv.topic]; ok {
				with = append(with, tv)
			}
		}
		return nil
	})
	if err != nil {
		return res, err
	}
	res.Skipped = candidates - len(without)
	narrow := narrowProjects(with)
	adj := loadLinkAdjacency(ctx, s)

	logGroups := map[string][]topicVec{}
	var nonLogs []topicVec
	var logOrder []string
	for _, q := range without {
		if q.isLog && strings.LastIndexByte(q.key, '#') > 0 {
			bk := baseLogKey(q.key)
			if _, ok := logGroups[bk]; !ok {
				logOrder = append(logOrder, bk)
			}
			logGroups[bk] = append(logGroups[bk], q)
			continue
		}
		nonLogs = append(nonLogs, q)
	}

	var assign []store.TopicAssign
	recordPick := func(q topicVec, topic string, cos, share float64) {
		if topic == "" {
			res.Skipped++
			return
		}
		if topic == q.topic {
			res.Unchanged++
			return
		}
		assign = append(assign, store.TopicAssign{Key: q.key, Topic: topic, Title: titles[topic]})
		res.Assigned = append(res.Assigned, TopicPick{
			Key:   q.key,
			Prev:  q.topic,
			Topic: topic,
			Cos:   math.Round(cos*1000) / 1000,
			Share: math.Round(share*1000) / 1000,
		})
	}

	for _, q := range nonLogs {
		topic, cos, share := classifyVec(q, with, narrow, adj[q.key], o.K, o.MinCos)
		recordPick(q, topic, cos, share)
	}
	for _, bk := range logOrder {
		chunks := logGroups[bk]
		sum := make([]float32, len(chunks[0].v))
		nbrs := map[string]bool{}
		for _, ch := range chunks {
			for i := range sum {
				if i < len(ch.v) {
					sum[i] += ch.v[i]
				}
			}
			for nb := range adj[ch.key] {
				nbrs[nb] = true
			}
		}
		agg := topicVec{key: bk, projects: chunks[0].projects, hosts: chunks[0].hosts, isLog: true, v: normTopicVec(sum)}
		topic, cos, share := classifyVec(agg, with, narrow, nbrs, o.K, o.MinCos)
		for _, ch := range chunks {
			recordPick(ch, topic, cos, share)
		}
	}
	if len(assign) == 0 || o.DryRun {
		return res, nil
	}
	if _, err := s.SetAutoTopics(ctx, assign); err != nil {
		return AutoTopicResult{}, err
	}
	return res, nil
}
