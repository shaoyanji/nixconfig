package main

// The contract is the point: these tests pin the four answers an agent can get
// (201 append, 200 replay, 400 refused, 401 unauthenticated) and the read shape
// the dashboard and every `agents:xs:list` call depend on. They run against a
// fake store on a real Unix socket, so the client path is exercised too.

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	_ "modernc.org/sqlite"
)

type fakeFrame struct {
	id    string
	hash  string
	topic string
}

// fakeXS is the slice of xs this shim uses: append, last, cas. It answers in the
// store's order — oldest first — which is what makes the reversal testable.
type fakeXS struct {
	mu     sync.Mutex
	frames []fakeFrame
	bodies map[string][]byte
}

func newFakeXS(t *testing.T) (*fakeXS, string) {
	t.Helper()
	socket := filepath.Join(t.TempDir(), "xs.sock")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatalf("listening on %s: %v", socket, err)
	}
	store := &fakeXS{bodies: map[string][]byte{}}
	server := &http.Server{Handler: store}
	go server.Serve(listener)
	t.Cleanup(func() { server.Close() })
	return store, socket
}

func (f *fakeXS) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	switch {
	case r.Method == "POST" && strings.HasPrefix(r.URL.Path, "/append/"):
		body, _ := io.ReadAll(r.Body)
		name := strings.TrimPrefix(r.URL.Path, "/append/")
		hash := fmt.Sprintf("hash%03d", len(f.frames)+1)
		f.frames = append(f.frames, fakeFrame{id: fmt.Sprintf("frame%03d", len(f.frames)+1), hash: hash, topic: name})
		f.bodies[hash] = body
		w.WriteHeader(http.StatusOK)
		fmt.Fprintf(w, `{"id":%q}`, f.frames[len(f.frames)-1].id)
	case r.Method == "GET" && strings.HasPrefix(r.URL.Path, "/last/"):
		name := strings.TrimPrefix(r.URL.Path, "/last/")
		limit := 50
		fmt.Sscanf(r.URL.Query().Get("last"), "%d", &limit)
		matching := make([]fakeFrame, 0, len(f.frames))
		for _, frame := range f.frames {
			if frame.topic == name {
				matching = append(matching, frame)
			}
		}
		start := len(matching) - limit
		if start < 0 {
			start = 0
		}
		var b strings.Builder
		for _, frame := range matching[start:] {
			fmt.Fprintf(&b, `{"id":%q,"hash":%q}`+"\n", frame.id, frame.hash)
		}
		w.Write([]byte(b.String()))
	case r.Method == "GET" && strings.HasPrefix(r.URL.Path, "/cas/"):
		body, ok := f.bodies[strings.TrimPrefix(r.URL.Path, "/cas/")]
		if !ok {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Write(body)
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

// seed appends a turn directly, in the canonical form the shim would write.
func (f *fakeXS) seed(t *testing.T, entry map[string]any) {
	t.Helper()
	body, err := canonical(entry)
	if err != nil {
		t.Fatalf("canonical: %v", err)
	}
	topic := turnTopic
	if entry["kind"] == "note" || entry["note"] != nil {
		topic = noteTopic
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	hash := fmt.Sprintf("hash%03d", len(f.frames)+1)
	f.frames = append(f.frames, fakeFrame{id: fmt.Sprintf("frame%03d", len(f.frames)+1), hash: hash, topic: topic})
	f.bodies[hash] = body
}

const testToken = "0123456789abcdef0123456789abcdef"

type harness struct {
	handler http.Handler
	store   *fakeXS
	socket  string
	dbPath  string
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	store, socket := newFakeXS(t)
	dbPath := filepath.Join(t.TempDir(), "dedup.sqlite")
	dedupStore, err := openDedup(dbPath)
	if err != nil {
		t.Fatalf("open dedup: %v", err)
	}
	t.Cleanup(func() { dedupStore.db.Close() })
	s := &shim{
		store:  newXSStore(socket),
		dedup:  dedupStore,
		tokens: map[string]string{"test": testToken},
		writes: make(chan struct{}, 1),
	}
	return &harness{handler: s.routes(), store: store, socket: socket, dbPath: dbPath}
}

func (h *harness) do(t *testing.T, method, path string, body any, token string) *httptest.ResponseRecorder {
	t.Helper()
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatalf("marshal body: %v", err)
		}
		reader = strings.NewReader(string(raw))
	}
	req := httptest.NewRequest(method, path, reader)
	req.RemoteAddr = "127.0.0.1:1"
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	recorder := httptest.NewRecorder()
	h.handler.ServeHTTP(recorder, req)
	return recorder
}

func validTurn(id string) map[string]any {
	return map[string]any{
		"id":            id,
		"ts":            "2026-11-07T10:00:00Z",
		"source":        "buffY",
		"kind":          "turn",
		"subject":       "nixconfig:shim-port",
		"action":        "Ported the shim to Go",
		"rationale":     "the last Python in the turns path",
		"outcome":       "done",
		"base_commit":   "a7eb7d1e",
		"branch":        "main",
		"files_changed": []string{"modules/services/agent-turns/shim/main.go"},
		"commits":       []string{"a7eb7d1e"},
		"claims":        []string{"modules/services/agent-turns"},
	}
}

func decode(t *testing.T, recorder *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var payload map[string]any
	if err := json.Unmarshal(recorder.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decoding %q: %v", recorder.Body.String(), err)
	}
	return payload
}

func TestHealthNeedsNoToken(t *testing.T) {
	h := newHarness(t)
	recorder := h.do(t, "GET", "/healthz", nil, "")
	if recorder.Code != http.StatusOK {
		t.Fatalf("status %d, want 200", recorder.Code)
	}
	if ok, _ := decode(t, recorder)["ok"].(bool); !ok {
		t.Fatalf("body %q, want ok true", recorder.Body.String())
	}
}

func TestAuthIsRequiredAndRefused(t *testing.T) {
	h := newHarness(t)
	for name, token := range map[string]string{"missing": "", "wrong": strings.Repeat("x", 32)} {
		if recorder := h.do(t, "GET", "/v1/events", nil, token); recorder.Code != http.StatusUnauthorized {
			t.Fatalf("%s: GET status %d, want 401", name, recorder.Code)
		}
		if recorder := h.do(t, "POST", "/v1/events", validTurn(uuid(1)), token); recorder.Code != http.StatusUnauthorized {
			t.Fatalf("%s: POST status %d, want 401", name, recorder.Code)
		}
		if recorder := h.do(t, "GET", "/v1/notes", nil, token); recorder.Code != http.StatusUnauthorized {
			t.Fatalf("%s: notes GET status %d, want 401", name, recorder.Code)
		}
		if recorder := h.do(t, "POST", "/v1/notes", validNote(uuid(2)), token); recorder.Code != http.StatusUnauthorized {
			t.Fatalf("%s: notes POST status %d, want 401", name, recorder.Code)
		}
	}
}

func TestAppendStoresCanonicalAndReplays(t *testing.T) {
	h := newHarness(t)
	entry := validTurn(uuid(1))
	entry["action"] = "a <b> & c" // HTML-escaped in Go's default marshal, not here

	recorder := h.do(t, "POST", "/v1/events", entry, testToken)
	if recorder.Code != http.StatusCreated {
		t.Fatalf("status %d body %s, want 201", recorder.Code, recorder.Body.String())
	}
	payload := decode(t, recorder)
	if payload["duplicate"] != false || payload["id"] != "frame001" {
		t.Fatalf("body %v, want duplicate false and frame001", payload)
	}

	stored := h.store.bodies["hash001"]
	if !strings.HasPrefix(string(stored), `{"action":"a <b> & c","base_commit":`) {
		t.Fatalf("stored body %q is not sorted-key, compact, unescaped", stored)
	}
	if strings.Contains(string(stored), `\u003c`) {
		t.Fatalf("stored body %q escaped HTML", stored)
	}

	recorder = h.do(t, "POST", "/v1/events", entry, testToken)
	if recorder.Code != http.StatusOK {
		t.Fatalf("replay status %d, want 200", recorder.Code)
	}
	payload = decode(t, recorder)
	if payload["duplicate"] != true || payload["id"] != "frame001" {
		t.Fatalf("replay body %v, want duplicate true and the stored id", payload)
	}
	if len(h.store.frames) != 1 {
		t.Fatalf("store has %d frames, want 1 after a replay", len(h.store.frames))
	}
}

// TestMinimalBody is the shape every agent actually posts: no rationale key at
// all. It caught a bug the httptest suite could not see, because the fixture
// carried a rationale (`go run` against the built binary, 2026-11-07).
func TestMinimalBody(t *testing.T) {
	h := newHarness(t)
	entry := map[string]any{
		"id":      uuid(7),
		"ts":      "2026-11-07T10:00:00Z",
		"source":  "buffY",
		"kind":    "turn",
		"subject": "nixconfig:minimal",
		"action":  "posted the seven required fields and nothing else",
		"outcome": "done",
	}
	recorder := h.do(t, "POST", "/v1/events", entry, testToken)
	if recorder.Code != http.StatusCreated {
		t.Fatalf("status %d body %s, want 201", recorder.Code, recorder.Body.String())
	}
}

func validNote(id string) map[string]any {
	return map[string]any{
		"id":       id,
		"ts":       "2026-12-20T10:00:00Z",
		"source":   "buffY",
		"kind":     "decision",
		"note":     "note-shape",
		"title":    "A note has a stable id and one frame per version",
		"status":   "PROPOSED",
		"priority": "P2",
		"date":     "2026-12-20",
		"summary":  "The shim validates the note shape and appends each version to agent.notes.",
		"body":     "line one\nline two\nline three\nline four\nline five\nline six",
		"refs": map[string]any{
			"hosts":   []string{"delphi"},
			"modules": []string{"modules/services/agent-turns/shim/main.go"},
			"tasks":   []string{"ops:notes:add"},
			"docs":    []string{"docs/agent-turns.md"},
		},
		"links":      []string{"other-note"},
		"from":       []string{"parent-note"},
		"supersedes": []string{},
	}
}

// TestNoteAppendReplaysAndStaysOnItsTopic: a note is appended to agent.notes,
// never to agent.turns, and the same client UUID replays instead of appending.
func TestNoteAppendReplaysAndStaysOnItsTopic(t *testing.T) {
	h := newHarness(t)
	entry := validNote(uuid(21))
	recorder := h.do(t, "POST", "/v1/notes", entry, testToken)
	if recorder.Code != http.StatusCreated {
		t.Fatalf("status %d body %s, want 201", recorder.Code, recorder.Body.String())
	}
	if len(h.store.frames) != 1 || h.store.frames[0].topic != noteTopic {
		t.Fatalf("frames %+v, want one on %s", h.store.frames, noteTopic)
	}

	recorder = h.do(t, "POST", "/v1/notes", entry, testToken)
	if recorder.Code != http.StatusOK {
		t.Fatalf("replay status %d, want 200", recorder.Code)
	}
	if payload := decode(t, recorder); payload["duplicate"] != true || payload["id"] != "frame001" {
		t.Fatalf("replay body %v, want duplicate true and frame001", payload)
	}
	if len(h.store.frames) != 1 {
		t.Fatalf("store has %d frames, want 1 after a replay", len(h.store.frames))
	}

	if events := decode(t, h.do(t, "GET", "/v1/events", nil, testToken)); events["count"] != float64(0) {
		t.Fatalf("turn read count %v, want 0: a note must not appear in the turn log", events["count"])
	}
	if notes := decode(t, h.do(t, "GET", "/v1/notes", nil, testToken)); notes["count"] != float64(1) {
		t.Fatalf("note read count %v, want 1", notes["count"])
	}
}

func TestNoteValidationRefusals(t *testing.T) {
	cases := []struct {
		name   string
		mutate func(map[string]any)
		want   string
	}{
		{"unknown field", func(e map[string]any) { e["extra"] = "x" }, "unknown field(s): extra"},
		{"missing field", func(e map[string]any) { delete(e, "title") }, "missing field(s): title"},
		{"bad id", func(e map[string]any) { e["id"] = "not-a-uuid" }, "id must be a client-generated UUID"},
		{"bad ts", func(e map[string]any) { e["ts"] = "2026-12-20 10:00" }, "ts must be an RFC 3339"},
		{"bad source", func(e map[string]any) { e["source"] = "bad source!" }, "source must be a short agent name"},
		{"bad kind", func(e map[string]any) { e["kind"] = "turn" }, "kind must be one of"},
		{"bad note id", func(e map[string]any) { e["note"] = "Bad_ID" }, "note must match"},
		{"bad status", func(e map[string]any) { e["status"] = "DONE" }, "status must be one of"},
		{"empty title", func(e map[string]any) { e["title"] = "  " }, "title must not be empty"},
		{"title too long", func(e map[string]any) { e["title"] = strings.Repeat("a", 301) }, "title is longer than 300"},
		{"summary too long", func(e map[string]any) { e["summary"] = strings.Repeat("a", 401) }, "summary is longer than 400"},
		{"bad priority", func(e map[string]any) { e["priority"] = "P9" }, "priority must be P0-P6 or null"},
		{"bad date", func(e map[string]any) { e["date"] = "20-12-2026" }, "date must be YYYY-MM-DD or null"},
		{"priority null is allowed", func(e map[string]any) { e["priority"] = nil }, ""},
		{"date null is allowed", func(e map[string]any) { e["date"] = nil }, ""},
		{"refs not an object", func(e map[string]any) { e["refs"] = []string{"delphi"} }, "refs must be an object"},
		{"refs unknown key", func(e map[string]any) { e["refs"] = map[string]any{"owners": []string{"x"}} }, "refs has unknown key"},
		{"refs wrong type", func(e map[string]any) { e["refs"] = map[string]any{"hosts": "delphi"} }, "refs.hosts must be a list of strings"},
		{"from bad id", func(e map[string]any) { e["from"] = []string{"Not Valid"} }, "from entries must match"},
		{"links wrong type", func(e map[string]any) { e["links"] = "other" }, "links must be a list of note ids"},
		{"key material in refs", func(e map[string]any) {
			e["refs"] = map[string]any{"hosts": []string{"ghp_" + strings.Repeat("A", 24)}}
		}, "contains key material"},
		// Real notes talk about secrets (sops, api_key); the word heuristic is turns-only.
		{"credential word is allowed", func(e map[string]any) { e["body"] = "the secret lives in sops; the api_key field is empty" }, ""},
	}
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarness(t)
			entry := validNote(uuid(i + 200))
			tc.mutate(entry)
			recorder := h.do(t, "POST", "/v1/notes", entry, testToken)
			payload := decode(t, recorder)
			if tc.want == "" {
				if recorder.Code != http.StatusCreated {
					t.Fatalf("status %d body %v, want 201", recorder.Code, payload)
				}
				return
			}
			if recorder.Code != http.StatusBadRequest {
				t.Fatalf("status %d body %v, want 400", recorder.Code, payload)
			}
			if got, _ := payload["error"].(string); !strings.Contains(got, tc.want) {
				t.Fatalf("error %q, want it to contain %q", got, tc.want)
			}
		})
	}
}

// TestNotesFoldNewestAndFilter: the corpus read returns one event per note, the
// newest version of each, newest-updated first, and its filters apply to the
// newest version only.
func TestNotesFoldNewestAndFilter(t *testing.T) {
	h := newHarness(t)
	seedNote := func(id, note, title, status, kind string) map[string]any {
		entry := validNote(id)
		entry["note"] = note
		entry["title"] = title
		entry["status"] = status
		entry["kind"] = kind
		return entry
	}
	h.store.seed(t, seedNote(uuid(301), "same", "First version", "PROPOSED", "decision"))
	h.store.seed(t, seedNote(uuid(302), "same", "Second version", "ACCEPTED", "decision"))
	h.store.seed(t, seedNote(uuid(303), "other", "Another note", "OPEN", "open"))

	payload := decode(t, h.do(t, "GET", "/v1/notes", nil, testToken))
	if payload["count"] != float64(2) {
		t.Fatalf("count %v, want 2 (two notes from three frames)", payload["count"])
	}
	events := payload["events"].([]any)
	if len(events) != 2 {
		t.Fatalf("%d events, want 2", len(events))
	}
	first := events[0].(map[string]any)
	if first["note"] != "other" || first["_frame"] != "frame003" {
		t.Fatalf("first event %v, want the newest-updated note (other, frame003)", first)
	}
	second := events[1].(map[string]any)
	if second["title"] != "Second version" || second["_frame"] != "frame002" {
		t.Fatalf("second event %v, want the newest version of 'same' (frame002)", second)
	}

	byNote := decode(t, h.do(t, "GET", "/v1/notes?note=same", nil, testToken))
	if byNote["count"] != float64(1) {
		t.Fatalf("note filter count %v, want 1", byNote["count"])
	}
	if got := byNote["events"].([]any)[0].(map[string]any)["title"]; got != "Second version" {
		t.Fatalf("note filter returned %v, want the newest version", got)
	}

	// A filter applies to the folded (newest) version: the older PROPOSED version
	// of 'same' must not match a PROPOSED query.
	byStatus := decode(t, h.do(t, "GET", "/v1/notes?status=PROPOSED", nil, testToken))
	if byStatus["count"] != float64(0) {
		t.Fatalf("status filter count %v, want 0", byStatus["count"])
	}
	byKind := decode(t, h.do(t, "GET", "/v1/notes?kind=open", nil, testToken))
	if byKind["count"] != float64(1) {
		t.Fatalf("kind filter count %v, want 1", byKind["count"])
	}

	limited := decode(t, h.do(t, "GET", "/v1/notes?limit=1", nil, testToken))
	if limited["count"] != float64(2) || len(limited["events"].([]any)) != 1 {
		t.Fatalf("limit=1 count %v len %d, want 2 and 1", limited["count"], len(limited["events"].([]any)))
	}
	if recorder := h.do(t, "GET", "/v1/notes?limit=abc", nil, testToken); recorder.Code != http.StatusBadRequest {
		t.Fatalf("limit=abc status %d, want 400", recorder.Code)
	}
}

func TestValidationRefusals(t *testing.T) {
	cases := []struct {
		name   string
		mutate func(map[string]any)
		want   string
	}{
		{"unknown field", func(e map[string]any) { e["extra"] = "x" }, "unknown field(s): extra"},
		{"missing field", func(e map[string]any) { delete(e, "action") }, "missing field(s): action"},
		{"kind", func(e map[string]any) { e["kind"] = "note" }, "kind must be 'turn'"},
		{"id", func(e map[string]any) { e["id"] = "not-a-uuid" }, "id must be a client-generated UUID"},
		{"ts shape", func(e map[string]any) { e["ts"] = "2026-11-07 10:00" }, "ts must be an RFC 3339"},
		{"ts value", func(e map[string]any) { e["ts"] = "2026-13-07T10:00:00Z" }, "ts is not a valid timestamp"},
		{"source", func(e map[string]any) { e["source"] = "bad source!" }, "source must be a short agent name"},
		{"empty subject", func(e map[string]any) { e["subject"] = "  " }, "subject must not be empty"},
		{"empty action", func(e map[string]any) { e["action"] = "" }, "action must not be empty"},
		{"outcome", func(e map[string]any) { e["outcome"] = "finished" }, "outcome must be done"},
		{"blocked without note", func(e map[string]any) { e["outcome"] = "blocked" }, "one-line note"},
		{"subject too long", func(e map[string]any) { e["subject"] = strings.Repeat("a", 201) }, "subject is longer than 200"},
		// The Python shim str()s a non-string outcome before its regex, so a
		// number fails on the enum, not on the type.
		{"outcome not a string", func(e map[string]any) { e["outcome"] = 3 }, "outcome must be done"},
		{"rationale null is allowed", func(e map[string]any) { e["rationale"] = nil }, ""},
		{"base_commit", func(e map[string]any) { e["base_commit"] = "HEAD" }, "base_commit must be a git commit hash"},
		{"branch", func(e map[string]any) { e["branch"] = "bad branch" }, "branch must be a branch name"},
		{"claims shape", func(e map[string]any) { e["claims"] = "one area" }, "claims must be a list of strings"},
		{"commits", func(e map[string]any) { e["commits"] = []string{"zzz"} }, "commits must be git commit hashes"},
		{"key material", func(e map[string]any) {
			e["action"] = "-----BEGIN OPENSSH PRIVATE KEY-----"
		}, "contains key material"},
		{"credential word", func(e map[string]any) { e["action"] = "set the api_key" }, "reads like it contains a credential"},
		{"credential in claims", func(e map[string]any) { e["claims"] = []string{"the refresh_token field"} }, "reads like it contains a credential"},
	}
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarness(t)
			entry := validTurn(uuid(i + 100))
			tc.mutate(entry)
			recorder := h.do(t, "POST", "/v1/events", entry, testToken)
			payload := decode(t, recorder)
			if tc.want == "" {
				if recorder.Code != http.StatusCreated {
					t.Fatalf("status %d body %v, want 201", recorder.Code, payload)
				}
				return
			}
			if recorder.Code != http.StatusBadRequest {
				t.Fatalf("status %d body %v, want 400", recorder.Code, payload)
			}
			if got, _ := payload["error"].(string); !strings.Contains(got, tc.want) {
				t.Fatalf("error %q, want it to contain %q", got, tc.want)
			}
		})
	}
}

func TestMalformedBodies(t *testing.T) {
	h := newHarness(t)
	for name, body := range map[string]string{
		"array":   `[1,2]`,
		"garbage": `{"id":`,
		"empty":   ``,
	} {
		req := httptest.NewRequest("POST", "/v1/events", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+testToken)
		recorder := httptest.NewRecorder()
		h.handler.ServeHTTP(recorder, req)
		if recorder.Code != http.StatusBadRequest {
			t.Fatalf("%s: status %d, want 400", name, recorder.Code)
		}
	}
}

func TestReadIsNewestFirstAndFilters(t *testing.T) {
	h := newHarness(t)
	for i := 1; i <= 5; i++ {
		entry := validTurn(uuid(i))
		entry["ts"] = fmt.Sprintf("2026-11-0%dT10:00:00Z", i)
		entry["subject"] = fmt.Sprintf("repo%d:task", i)
		entry["source"] = []string{"alpha", "beta"}[i%2]
		h.store.seed(t, entry)
	}

	// Unfiltered stays one page: the store is asked for `limit` frames, so both
	// numbers are the page size, not the log size.
	payload := decode(t, h.do(t, "GET", "/v1/events?limit=2", nil, testToken))
	if payload["count"] != float64(2) || payload["scanned"] != float64(2) {
		t.Fatalf("count/scanned %v/%v, want 2/2", payload["count"], payload["scanned"])
	}
	events := payload["events"].([]any)
	if len(events) != 2 {
		t.Fatalf("%d events, want 2", len(events))
	}
	first := events[0].(map[string]any)
	if first["subject"] != "repo5:task" || first["_frame"] != "frame005" {
		t.Fatalf("first event %v, want the newest (repo5:task)", first)
	}

	filtered := decode(t, h.do(t, "GET", "/v1/events?repo=repo3", nil, testToken))
	if filtered["count"] != float64(1) || filtered["truncated"] != false {
		t.Fatalf("repo filter %v, want 1 match and truncated false", filtered)
	}
	if events := filtered["events"].([]any); events[0].(map[string]any)["subject"] != "repo3:task" {
		t.Fatalf("repo filter returned %v", events)
	}

	bySource := decode(t, h.do(t, "GET", "/v1/events?source=beta", nil, testToken))
	if bySource["count"] != float64(3) {
		t.Fatalf("source filter count %v, want 3", bySource["count"])
	}

	clamped := decode(t, h.do(t, "GET", "/v1/events?limit=0", nil, testToken))
	if len(clamped["events"].([]any)) != 1 {
		t.Fatalf("limit=0 returned %d events, want the clamp to 1", len(clamped["events"].([]any)))
	}
	if recorder := h.do(t, "GET", "/v1/events?limit=abc", nil, testToken); recorder.Code != http.StatusBadRequest {
		t.Fatalf("limit=abc status %d, want 400", recorder.Code)
	}
}

func TestUpdatesAndDeletesAreRefused(t *testing.T) {
	h := newHarness(t)
	for _, method := range []string{"PUT", "PATCH", "DELETE"} {
		recorder := h.do(t, method, "/v1/events", nil, testToken)
		if recorder.Code != http.StatusMethodNotAllowed {
			t.Fatalf("%s status %d, want 405", method, recorder.Code)
		}
		if recorder.Header().Get("Allow") != "GET, POST" {
			t.Fatalf("%s Allow header %q", method, recorder.Header().Get("Allow"))
		}
	}
	if recorder := h.do(t, "GET", "/v1/nope", nil, testToken); recorder.Code != http.StatusNotFound {
		t.Fatalf("unknown path status %d, want 404", recorder.Code)
	}
}

// TestLegacyDedupRows is the cutover test: the Python shim's sqlite file must be
// read as-is, or the first replay after the switch appends a second turn.
func TestLegacyDedupRows(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "dedup.sqlite")
	legacy, err := sql.Open("sqlite", "file:"+dbPath)
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	if _, err := legacy.Exec(`CREATE TABLE turn_dedup (
		client_uuid TEXT PRIMARY KEY, frame_id TEXT NOT NULL, created_at TEXT NOT NULL)`); err != nil {
		t.Fatalf("schema: %v", err)
	}
	if _, err := legacy.Exec(
		"INSERT INTO turn_dedup VALUES (?, ?, ?)", uuid(9), "frame-legacy", "2026-11-06T20:00:00+00:00",
	); err != nil {
		t.Fatalf("seed: %v", err)
	}
	legacy.Close()

	store, socket := newFakeXS(t)
	dedupStore, err := openDedup(dbPath)
	if err != nil {
		t.Fatalf("openDedup on the legacy file: %v", err)
	}
	defer dedupStore.db.Close()
	s := &shim{store: newXSStore(socket), dedup: dedupStore, tokens: map[string]string{"test": testToken}, writes: make(chan struct{}, 1)}
	h := &harness{handler: s.routes(), store: store}

	recorder := h.do(t, "POST", "/v1/events", validTurn(uuid(9)), testToken)
	if recorder.Code != http.StatusOK {
		t.Fatalf("status %d body %s, want 200 replay", recorder.Code, recorder.Body.String())
	}
	if payload := decode(t, recorder); payload["id"] != "frame-legacy" {
		t.Fatalf("body %v, want the legacy frame id", payload)
	}
	if len(store.frames) != 0 {
		t.Fatalf("%d frames appended, want none", len(store.frames))
	}
}

func uuid(n int) string {
	return fmt.Sprintf("00000000-0000-4000-8000-%012d", n)
}
