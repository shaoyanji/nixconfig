package xs

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeShim is the two-route contract: POST appends, GET returns the page the
// test seeded. It records bodies so a queued replay can be counted exactly.
type fakeShim struct {
	mu      sync.Mutex
	posts   []Turn
	page    Page
	wide    *Page
	status  int
	message string
	auth    string
	query   url.Values
}

func (f *fakeShim) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.auth = r.Header.Get("Authorization")
	switch {
	case r.Method == http.MethodGet && r.URL.Path == "/v1/events":
		f.query = r.URL.Query()
		w.Header().Set("Content-Type", "application/json")
		page := f.page
		if f.wide != nil && r.URL.Query().Get("limit") == "200" {
			page = *f.wide
		}
		// The real shim narrows the events on a source= parameter, which is the
		// trap the CLI must not fall into: a close posted by another agent then
		// never reaches the liveness rule.
		if src := r.URL.Query().Get("source"); src != "" {
			kept := make([]Turn, 0, len(page.Events))
			for _, turn := range page.Events {
				if turn.Source == src {
					kept = append(kept, turn)
				}
			}
			page.Events = kept
			page.Count, page.Scanned = len(kept), len(kept)
		}
		_ = json.NewEncoder(w).Encode(page)
	case r.Method == http.MethodPost && r.URL.Path == "/v1/events":
		var turn Turn
		if err := json.NewDecoder(r.Body).Decode(&turn); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			fmt.Fprint(w, `{"error":"bad body"}`)
			return
		}
		f.posts = append(f.posts, turn)
		if f.status != 0 && f.status != http.StatusCreated {
			w.WriteHeader(f.status)
			fmt.Fprintf(w, `{"error":%q}`, f.message)
			return
		}
		w.WriteHeader(http.StatusCreated)
		fmt.Fprintf(w, `{"id":"frame-%d","client_uuid":%q,"duplicate":false}`, len(f.posts), turn.ID)
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

func newHarness(t *testing.T, shim *fakeShim) (*httptest.Server, func(args ...string) (int, string, string)) {
	t.Helper()
	server := httptest.NewServer(shim)
	t.Cleanup(server.Close)
	t.Setenv("XS_TURNS_URL", server.URL)
	t.Setenv("AGENT_TURNS_TOKEN", "test-token")
	state := t.TempDir()
	t.Setenv("XDG_STATE_HOME", state)
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	run := func(args ...string) (int, string, string) {
		var stdout, stderr bytes.Buffer
		code := Run(args, &stdout, &stderr)
		return code, stdout.String(), stderr.String()
	}
	return server, run
}

func TestPostBuildsAValidTurn(t *testing.T) {
	shim := &fakeShim{}
	_, run := newHarness(t, shim)

	code, stdout, stderr := run("post",
		"--subject", "nixconfig:xs-go-domain-1206",
		"--action", "landed: the xs domain answers list/live/post",
		"--outcome", "done",
		"--rationale", "one binary replaces the inline curl+jq readers",
		"--source", "vera-free-pi",
		"--claims", "tools/os/internal/xs,tools/os/main.go",
		"--files", "tools/os/internal/xs/main.go",
		"--quiet",
	)
	if code != 0 {
		t.Fatalf("post exit %d: %s", code, stderr)
	}
	if len(shim.posts) != 1 {
		t.Fatalf("posted %d turns, want 1", len(shim.posts))
	}
	got := shim.posts[0]
	if got.Subject != "nixconfig:xs-go-domain-1206" || got.Kind != "turn" || got.Outcome != "done" {
		t.Fatalf("unexpected turn: %+v", got)
	}
	if !uuidRe.MatchString(got.ID) {
		t.Fatalf("id is not a UUID: %q", got.ID)
	}
	if _, err := time.Parse(time.RFC3339, got.TS); err != nil {
		t.Fatalf("ts is not RFC 3339: %q", got.TS)
	}
	if got.Source != "vera-free-pi" || len(got.Claims) != 2 || got.Rationale == nil {
		t.Fatalf("fields lost: %+v", got)
	}
	if shim.auth != "Bearer test-token" {
		t.Fatalf("auth header %q", shim.auth)
	}
	if strings.TrimSpace(stdout) != "" {
		t.Fatalf("--quiet still printed %q", stdout)
	}
}

func TestPostRefusesBlockedWithoutNote(t *testing.T) {
	shim := &fakeShim{}
	_, run := newHarness(t, shim)
	code, _, stderr := run("post", "--subject", "nixconfig:x", "--action", "a", "--outcome", "blocked", "--source", "vera-free-pi")
	if code != 2 {
		t.Fatalf("exit %d, want 2 (%s)", code, stderr)
	}
	if len(shim.posts) != 0 {
		t.Fatalf("a bad body reached the shim: %+v", shim.posts)
	}
}

func TestPostRefusesLongAction(t *testing.T) {
	shim := &fakeShim{}
	_, run := newHarness(t, shim)
	code, _, _ := run("post", "--subject", "nixconfig:x", "--action", strings.Repeat("a", 501), "--source", "vera-free-pi")
	if code != 2 {
		t.Fatalf("exit %d, want 2", code)
	}
}

func TestPostRejectionIsExitFiveAndNotQueued(t *testing.T) {
	shim := &fakeShim{status: http.StatusBadRequest, message: "outcome must be done, in_progress, blocked or failed"}
	_, run := newHarness(t, shim)
	code, _, stderr := run("post", "--subject", "nixconfig:x", "--action", "a", "--source", "vera-free-pi")
	if code != 5 {
		t.Fatalf("exit %d, want 5 (%s)", code, stderr)
	}
	depth, err := DefaultQueue().Depth()
	if err != nil || depth != 0 {
		t.Fatalf("a 400 was queued: depth %d err %v", depth, err)
	}
}

func TestTransportFailureQueuesAndReplays(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	t.Setenv("AGENT_TURNS_TOKEN", "test-token")
	// Port 1 on loopback is a transport failure, not an auth or schema answer.
	t.Setenv("XS_TURNS_URL", "http://127.0.0.1:1")

	var stdout, stderr bytes.Buffer
	code := Run([]string{"post", "--subject", "nixconfig:first", "--action", "a", "--source", "vera-free-pi"}, &stdout, &stderr)
	if code != 4 {
		t.Fatalf("exit %d, want 4 (%s)", code, stderr.String())
	}
	depth, err := DefaultQueue().Depth()
	if err != nil || depth != 1 {
		t.Fatalf("queue depth %d err %v, want 1", depth, err)
	}

	shim := &fakeShim{}
	server := httptest.NewServer(shim)
	defer server.Close()
	t.Setenv("XS_TURNS_URL", server.URL)

	stdout.Reset()
	stderr.Reset()
	code = Run([]string{"post", "--subject", "nixconfig:second", "--action", "b", "--source", "vera-free-pi"}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("replay post exit %d: %s", code, stderr.String())
	}
	if len(shim.posts) != 2 {
		t.Fatalf("shim saw %d posts, want 2 (queued first, then new)", len(shim.posts))
	}
	if shim.posts[0].Subject != "nixconfig:first" || shim.posts[1].Subject != "nixconfig:second" {
		t.Fatalf("replay order lost: %+v", shim.posts)
	}
	depth, _ = DefaultQueue().Depth()
	if depth != 0 {
		t.Fatalf("queue still holds %d", depth)
	}
}

// A drain must not hold the queue lock across the network. Holding it made a
// writer that arrived mid-drain wait out withLock's deadline and lose the body it
// was trying to keep — the exact situation the queue exists for. The append now
// proceeds during the post, and the drain drops only the entries it settled (by
// client UUID), so the appended turn survives the rewrite and stays behind it.
func TestQueueReplayDoesNotHoldTheLockAcrossTheNetwork(t *testing.T) {
	q := Queue{Dir: t.TempDir()}
	first := Turn{
		ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "vera-free-pi", Kind: "turn", Subject: "nixconfig:queued-first", Action: "first", Outcome: "done",
	}
	if err := q.Append(first); err != nil {
		t.Fatal(err)
	}

	postStarted := make(chan struct{})
	releasePost := make(chan struct{})
	var releaseOnce sync.Once
	// Released on every path: a failing assertion that left the post parked would
	// make the deferred server.Close hang for its own timeout and hide the reason.
	release := func() { releaseOnce.Do(func() { close(releasePost) }) }
	defer release()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/v1/events" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		close(postStarted)
		<-releasePost
		w.WriteHeader(http.StatusCreated)
		fmt.Fprint(w, `{"id":"frame-1","client_uuid":"x","duplicate":false}`)
	}))
	defer server.Close()

	replayDone := make(chan error, 1)
	go func() {
		_, err := q.Replay(context.Background(), &Client{BaseURL: server.URL, Token: "test-token"})
		replayDone <- err
	}()
	select {
	case <-postStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("replay did not reach the shim")
	}

	second := first
	second.ID = "464e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c112"
	second.Subject = "nixconfig:queued-second"
	appendDone := make(chan error, 1)
	go func() {
		appendDone <- q.Append(second)
	}()

	select {
	case err := <-appendDone:
		if err != nil {
			release()
			t.Fatalf("append during the drain failed: %v", err)
		}
	case <-time.After(2 * time.Second):
		release()
		t.Fatal("the append blocked while the replay was posting: the lock is held across the network")
	}

	release()
	if err := <-replayDone; err != nil {
		t.Fatalf("replay: %v", err)
	}
	entries, err := q.Load()
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 || entries[0].Subject != "nixconfig:queued-second" {
		t.Fatalf("the append was lost or out of order: %+v", entries)
	}
}

// Two drains of the same queue are safe because the client UUID is the dedup key:
// both may post an entry, the shim stores one, and both drop it. Nothing is
// duplicated in the ledger and nothing is left behind.
func TestQueueConcurrentReplaysStoreEachEntryOnce(t *testing.T) {
	q := Queue{Dir: t.TempDir()}
	for i := 0; i < 5; i++ {
		turn := Turn{
			ID: fmt.Sprintf("564e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c11%d", i), TS: time.Now().UTC().Format(time.RFC3339),
			Source: "lane", Kind: "turn", Subject: fmt.Sprintf("nixconfig:queued-%d", i), Action: "queued", Outcome: "done",
		}
		if err := q.Append(turn); err != nil {
			t.Fatal(err)
		}
	}

	var mu sync.Mutex
	stored := map[string]int{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var turn Turn
		_ = json.NewDecoder(r.Body).Decode(&turn)
		mu.Lock()
		stored[turn.ID]++
		mu.Unlock()
		w.WriteHeader(http.StatusCreated)
		fmt.Fprintf(w, `{"id":"frame-%s","client_uuid":%q,"duplicate":false}`, turn.ID, turn.ID)
	}))
	defer server.Close()

	var wg sync.WaitGroup
	errs := make(chan error, 4)
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := q.Replay(context.Background(), &Client{BaseURL: server.URL, Token: "t"}); err != nil {
				errs <- err
			}
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatalf("replay: %v", err)
	}
	if len(stored) != 5 {
		t.Fatalf("stored %d distinct entries, want 5: %v", len(stored), stored)
	}
	entries, err := q.Load()
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 0 {
		t.Fatalf("queue still holds %d entries after four drains", len(entries))
	}
}

// Writers and a drain running together lose nothing: every appended turn is
// either stored or still on disk, and the queue is ordered.
func TestQueueConcurrentWritersAndDrainLoseNothing(t *testing.T) {
	q := Queue{Dir: t.TempDir()}
	var mu sync.Mutex
	stored := map[string]bool{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var turn Turn
		_ = json.NewDecoder(r.Body).Decode(&turn)
		mu.Lock()
		stored[turn.ID] = true
		mu.Unlock()
		w.WriteHeader(http.StatusCreated)
		fmt.Fprintf(w, `{"id":"frame-%s","client_uuid":%q,"duplicate":false}`, turn.ID, turn.ID)
	}))
	defer server.Close()

	done := make(chan struct{})
	go func() {
		for {
			select {
			case <-done:
				return
			default:
				_, _ = q.Replay(context.Background(), &Client{BaseURL: server.URL, Token: "t"})
			}
		}
	}()

	const writers, each = 8, 10
	var wg sync.WaitGroup
	for w := 0; w < writers; w++ {
		wg.Add(1)
		go func(w int) {
			defer wg.Done()
			for i := 0; i < each; i++ {
				turn := Turn{
					ID: fmt.Sprintf("664e1b2a-4d8d-4a1f-9b4f-9f4eb1a4%04d", w*each+i), TS: time.Now().UTC().Format(time.RFC3339),
					Source: "writer", Kind: "turn", Subject: fmt.Sprintf("nixconfig:w%d-%d", w, i), Action: "work", Outcome: "done",
				}
				if err := q.Append(turn); err != nil {
					t.Errorf("append: %v", err)
					return
				}
			}
		}(w)
	}
	wg.Wait()
	close(done)
	time.Sleep(50 * time.Millisecond)

	entries, err := q.Load()
	if err != nil {
		t.Fatal(err)
	}
	mu.Lock()
	for _, turn := range entries {
		if stored[turn.ID] {
			mu.Unlock()
			t.Fatalf("%s is both stored and still queued", turn.ID)
		}
	}
	total := len(stored) + len(entries)
	mu.Unlock()
	if total != writers*each {
		t.Fatalf("wrote %d turns, accounted for %d (stored %d, queued %d)", writers*each, total, len(stored), len(entries))
	}
}

// A host with no bearer is a supported shape (vera holds no fleet secret), so a
// post there must not evaporate: it queues, says why, and exits 3 because
// nothing was stored. The next run that holds a token replays it in order.
func TestNoTokenQueuesTheBodyAndKeepsExitThree(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	t.Setenv("AGENT_TURNS_TOKEN", "")
	t.Setenv("AGENT_TURNS_TOKEN_FILE", "")
	shim := &fakeShim{}
	server := httptest.NewServer(shim)
	defer server.Close()
	t.Setenv("XS_TURNS_URL", server.URL)

	var stdout, stderr bytes.Buffer
	code := Run([]string{"post", "--subject", "nixconfig:tokenless", "--action", "queued without a bearer", "--source", "vera"}, &stdout, &stderr)
	if code != 3 {
		t.Fatalf("exit %d, want 3 (%s)", code, stderr.String())
	}
	if len(shim.posts) != 0 {
		t.Fatalf("sent without a token: %+v", shim.posts)
	}
	if !strings.Contains(stderr.String(), "queued") {
		t.Fatalf("stderr did not say the body was queued: %q", stderr.String())
	}
	entries, err := DefaultQueue().Load()
	if err != nil || len(entries) != 1 {
		t.Fatalf("queue depth %d err %v, want 1", len(entries), err)
	}
	if entries[0].Subject != "nixconfig:tokenless" || entries[0].Outcome != "done" {
		t.Fatalf("queued body lost its fields: %+v", entries[0])
	}

	// A later run with a token replays it before its own body, and the ledger
	// keeps the order the work happened in.
	t.Setenv("AGENT_TURNS_TOKEN", "test-token")
	stdout.Reset()
	stderr.Reset()
	code = Run([]string{"post", "--subject", "nixconfig:withtoken", "--action", "second", "--source", "vera"}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("replay exit %d: %s", code, stderr.String())
	}
	if len(shim.posts) != 2 || shim.posts[0].Subject != "nixconfig:tokenless" || shim.posts[1].Subject != "nixconfig:withtoken" {
		t.Fatalf("replay order lost: %+v", shim.posts)
	}
}

func TestDuplicatePostSucceeds(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		fmt.Fprint(w, `{"id":"frame-1","client_uuid":"x","duplicate":true}`)
	}))
	defer server.Close()
	t.Setenv("XS_TURNS_URL", server.URL)
	t.Setenv("AGENT_TURNS_TOKEN", "t")
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	var stdout, stderr bytes.Buffer
	code := Run([]string{"post", "--subject", "nixconfig:x", "--action", "a", "--source", "vera-free-pi", "--id", "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111"}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("duplicate 200 exit %d: %s", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "already stored") {
		t.Fatalf("stdout %q", stdout.String())
	}
}

func TestListCollisionOnClaimOverlap(t *testing.T) {
	turn := Turn{
		ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "other-lane", Kind: "turn", Subject: "nixconfig:other-task",
		Action: "claim: scripts", Outcome: "in_progress", Claims: []string{"scripts/task"},
	}
	shim := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{turn}}}
	_, run := newHarness(t, shim)

	code, _, stderr := run("list", "--repo", "nixconfig", "--claim", "scripts/task/xs-turn.jq", "--quiet")
	if code != 1 {
		t.Fatalf("overlap exit %d, want 1 (%s)", code, stderr)
	}

	code, _, _ = run("list", "--repo", "nixconfig", "--claim", "tools/os/internal/xs", "--quiet")
	if code != 0 {
		t.Fatalf("unrelated claim exit %d, want 0", code)
	}

	// `repo` alone is not a collision: it lists other people's work.
	code, _, _ = run("list", "--repo", "nixconfig", "--quiet")
	if code != 0 {
		t.Fatalf("repo-only list exit %d, want 0", code)
	}
}

func TestListSubjectCollisionClosesOnNewerDone(t *testing.T) {
	old := Turn{
		ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: time.Now().Add(-2 * time.Hour).UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:same", Action: "claim", Outcome: "in_progress",
	}
	done := Turn{
		ID: "464e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c112", TS: time.Now().Add(-time.Hour).UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:same", Action: "landed", Outcome: "done",
	}
	shim := &fakeShim{page: Page{Count: 2, Scanned: 2, Events: []Turn{old, done}}}
	_, run := newHarness(t, shim)
	code, _, stderr := run("list", "--subject", "nixconfig:same", "--quiet")
	if code != 0 {
		t.Fatalf("a newer done did not close the claim: exit %d (%s)", code, stderr)
	}
}

func TestLiveStaleDoesNotFail(t *testing.T) {
	old := Turn{
		ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: time.Now().Add(-10 * 24 * time.Hour).UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:old", Action: "claim", Outcome: "in_progress",
	}
	shim := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{old}}}
	_, run := newHarness(t, shim)
	code, stdout, _ := run("live", "--quiet")
	if code != 0 {
		t.Fatalf("stale exit %d, want 0", code)
	}
	if !strings.Contains(stdout, "stale 10d nixconfig:old") {
		t.Fatalf("stdout %q", stdout)
	}

	fresh := old
	fresh.TS = time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)
	shim2 := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{fresh}}}
	_, run2 := newHarness(t, shim2)
	code, _, _ = run2("live", "--quiet")
	if code != 1 {
		t.Fatalf("live exit %d, want 1", code)
	}
}

func TestHealthNeedsNoToken(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/healthz" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		fmt.Fprint(w, `{"ok":true}`)
	}))
	defer server.Close()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	t.Setenv("XS_TURNS_URL", server.URL)
	t.Setenv("AGENT_TURNS_TOKEN", "")
	var stdout, stderr bytes.Buffer
	if code := Run([]string{"health"}, &stdout, &stderr); code != 0 {
		t.Fatalf("health exit %d: %s", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "ok") {
		t.Fatalf("stdout %q", stdout.String())
	}
}

func TestTokenFromFleetEnv(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	t.Setenv("AGENT_TURNS_TOKEN", "")
	envDir := filepath.Join(home, ".config", "fleet")
	if err := os.MkdirAll(envDir, 0o700); err != nil {
		t.Fatal(err)
	}
	body := "# credential plane\nAGENT_TURNS_TOKEN=from-file\nOTHER=do-not-read\n"
	if err := os.WriteFile(filepath.Join(envDir, "env"), []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	token, err := ResolveToken()
	if err != nil || token != "from-file" {
		t.Fatalf("token %q err %v", token, err)
	}
}

func TestQueueCommandReportsDepth(t *testing.T) {
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	q := DefaultQueue()
	turn := Turn{ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: time.Now().UTC().Format(time.RFC3339), Source: "vera-free-pi", Kind: "turn", Subject: "nixconfig:q", Action: "a", Outcome: "done"}
	if err := q.Append(turn); err != nil {
		t.Fatal(err)
	}
	var stdout, stderr bytes.Buffer
	if code := Run([]string{"queue", "--json"}, &stdout, &stderr); code != 0 {
		t.Fatalf("queue exit %d: %s", code, stderr.String())
	}
	var payload struct {
		Depth int `json:"depth"`
	}
	if err := json.Unmarshal(stdout.Bytes(), &payload); err != nil {
		t.Fatalf("queue json: %v (%s)", err, stdout.String())
	}
	if payload.Depth != 1 {
		t.Fatalf("depth %d, want 1", payload.Depth)
	}
}

func TestOverlap(t *testing.T) {
	cases := []struct {
		a, b string
		want bool
	}{
		{"scripts/task", "scripts/task/xs-turn.jq", true},
		{"scripts/task/xs-turn.jq", "scripts/task", true},
		{"scripts/task", "scripts/other", false},
		{"", "tools/os", false},
		{"tools/os", "", false},
	}
	for _, c := range cases {
		if got := Overlap(c.a, c.b); got != c.want {
			t.Errorf("Overlap(%q,%q)=%v want %v", c.a, c.b, got, c.want)
		}
	}
}

func TestLiveStatesNewestWinsAndSorts(t *testing.T) {
	now := time.Now().UTC()
	events := []Turn{
		{Subject: "b", TS: now.Add(-2 * time.Hour).Format(time.RFC3339), Outcome: "in_progress"},
		{Subject: "a", TS: now.Add(-3 * time.Hour).Format(time.RFC3339), Outcome: "blocked: needs a key"},
		{Subject: "a", TS: now.Add(-time.Hour).Format(time.RFC3339), Outcome: "done"},
		{Subject: "c", TS: now.Add(-4 * time.Hour).Format(time.RFC3339), Outcome: "done"},
	}
	live := LiveStates(events, 7*24*time.Hour, now)
	if len(live) != 1 || live[0].Subject != "b" {
		t.Fatalf("live %+v", live)
	}
}

func TestClaimVerdictReadsTheWidePage(t *testing.T) {
	// The displayed page is one row of unrelated work; the live claim is only
	// in the 200-row verdict read. Trusting the display page would miss it.
	display := Turn{
		ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:elsewhere", Action: "a", Outcome: "done",
	}
	held := Turn{
		ID: "464e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c112", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:held", Action: "claim", Outcome: "in_progress",
		Claims: []string{"scripts/task"},
	}
	shim := &fakeShim{
		page: Page{Count: 500, Scanned: 500, Events: []Turn{display}},
		wide: &Page{Count: 1, Scanned: 500, Events: []Turn{held}},
	}
	_, run := newHarness(t, shim)
	code, _, stderr := run("list", "--repo", "nixconfig", "--claim", "scripts/task/xs-turn.jq", "--quiet")
	if code != 1 {
		t.Fatalf("wide-page claim missed: exit %d (%s)", code, stderr)
	}
}

func TestShowAcceptsFlagsAfterTheSubject(t *testing.T) {
	turn := Turn{
		ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:show", Action: "a", Outcome: "done",
	}
	shim := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{turn}}}
	_, run := newHarness(t, shim)
	for _, args := range [][]string{
		{"show", "nixconfig:show", "--limit", "1"},
		{"show", "--limit", "1", "nixconfig:show"},
	} {
		code, stdout, stderr := run(args...)
		if code != 0 {
			t.Fatalf("%v exit %d (%s)", args, code, stderr)
		}
		if !strings.Contains(stdout, "nixconfig:show") {
			t.Fatalf("%v stdout %q", args, stdout)
		}
	}
}

func TestLiveWithAgentsIsOneEnvelope(t *testing.T) {
	now := time.Now().UTC()
	live := Turn{
		ID: "364e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c111", TS: now.Add(-time.Hour).Format(time.RFC3339),
		Source: "lane-a", Kind: "turn", Subject: "nixconfig:a", Action: "claim", Outcome: "in_progress",
	}
	done := Turn{
		ID: "464e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c112", TS: now.Add(-2 * time.Hour).Format(time.RFC3339),
		Source: "lane-b", Kind: "turn", Subject: "nixconfig:b", Action: "landed", Outcome: "done",
	}
	shim := &fakeShim{page: Page{Count: 2, Scanned: 2, Events: []Turn{live, done}}}
	_, run := newHarness(t, shim)
	code, stdout, stderr := run("live", "--format", "json", "--with-agents", "--quiet")
	if code != 1 {
		t.Fatalf("exit %d, want 1 (%s)", code, stderr)
	}
	var report LiveReport
	if err := json.Unmarshal([]byte(stdout), &report); err != nil {
		t.Fatalf("envelope: %v (%s)", err, stdout)
	}
	if len(report.Live) != 1 || report.Live[0].Subject != "nixconfig:a" {
		t.Fatalf("live rows %+v", report.Live)
	}
	if len(report.Agents) != 2 {
		t.Fatalf("agents %+v, want the done lane too", report.Agents)
	}
	if report.Agents[0].Source != "lane-a" || report.Agents[1].Source != "lane-b" {
		t.Fatalf("agents order %+v", report.Agents)
	}
	if report.Scanned != 2 || report.Truncated {
		t.Fatalf("metadata lost: %+v", report)
	}
}

func TestLiveWithAgentsNeedsJSON(t *testing.T) {
	shim := &fakeShim{}
	_, run := newHarness(t, shim)
	code, _, _ := run("live", "--with-agents")
	if code != 2 {
		t.Fatalf("exit %d, want 2", code)
	}
}

func TestStaleWindowPrefersMinutes(t *testing.T) {
	if got := staleWindow(7, 45); got != 45*time.Minute {
		t.Fatalf("minutes override: %v", got)
	}
	if got := staleWindow(7, 0); got != 7*24*time.Hour {
		t.Fatalf("days: %v", got)
	}
}

// The incident this mirrors (2026-11-29): a lane claimed hosts/lumi and
// committed AGENTS.nix, so CLAIM=AGENTS.nix read clear and two commits landed
// 49 s apart. scripts/task/xs-turn-query.jq defines area() as claims plus
// files_changed for exactly this case; the Go model must agree, or `os xs list
// --claim` answers "clear" to the one collision that already cost a rebase.
func TestCollisionReadsTheFilesALaneEditedNotOnlyItsClaims(t *testing.T) {
	live := []Live{{
		Subject: "nixconfig:lumi-lane",
		Turn: Turn{
			ID: "564e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c113", TS: time.Now().UTC().Format(time.RFC3339),
			Source: "other-lane", Kind: "turn", Subject: "nixconfig:lumi-lane",
			Action: "claim: hosts/lumi", Outcome: "in_progress",
			Claims:       []string{"hosts/lumi"},
			FilesChanged: []string{"AGENTS.nix"},
		},
	}}
	if row, hit := Collision(live, "", "AGENTS.nix"); !hit {
		t.Fatalf("an edited file did not collide: %+v", row)
	}
	// The claimed path still collides, and an unrelated path still does not.
	if _, hit := Collision(live, "", "hosts/lumi"); !hit {
		t.Fatal("the claim itself stopped colliding")
	}
	if _, hit := Collision(live, "", "modules/global/user.nix"); hit {
		t.Fatal("an unrelated path collided")
	}
	// A stale lane is reported, not gating.
	stale := []Live{live[0]}
	stale[0].Stale = true
	if _, hit := Collision(stale, "", "AGENTS.nix"); hit {
		t.Fatal("a stale lane gated")
	}
}

// Drift is the other half of the 2026-11-29 incident: the edited paths no claim
// covers. scripts/task/xs-turn-query.jq has carried drift($e) since; the Go model
// dropped it, so `os xs live` could not show a lane working outside its claim.
func TestDriftNamesTheEditedFilesNoClaimCovers(t *testing.T) {
	cases := []struct {
		name   string
		claims []string
		edited []string
		want   []string
	}{
		{"claim covers one file, not the other", []string{"hosts/lumi"}, []string{"AGENTS.nix", "hosts/lumi/x.nix"}, []string{"AGENTS.nix"}},
		{"no claims, so every edit drifts", nil, []string{"AGENTS.nix", "flake/checks.nix"}, []string{"AGENTS.nix", "flake/checks.nix"}},
		{"directory claim covers its children", []string{"docs"}, []string{"docs/ops/vera-ingress.md"}, nil},
		{"no edits, no drift", []string{"hosts/lumi"}, nil, nil},
	}
	for _, tc := range cases {
		got := Turn{Claims: tc.claims, FilesChanged: tc.edited}.Drift()
		if strings.Join(got, ",") != strings.Join(tc.want, ",") {
			t.Fatalf("%s: drift %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestLiveRowCarriesDriftInEveryFormat(t *testing.T) {
	turn := Turn{
		ID: "664e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c114", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "other-lane", Kind: "turn", Subject: "nixconfig:lumi-lane",
		Action: "claim: hosts/lumi", Outcome: "in_progress",
		Claims: []string{"hosts/lumi"}, FilesChanged: []string{"AGENTS.nix"},
	}
	shim := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{turn}}}
	_, run := newHarness(t, shim)

	code, stdout, stderr := run("live", "--format", "json", "--quiet")
	if code != 1 {
		t.Fatalf("live exit %d, want 1 for a live claim (%s)", code, stderr)
	}
	var rows []Live
	if err := json.Unmarshal([]byte(stdout), &rows); err != nil {
		t.Fatalf("live json: %v", err)
	}
	if len(rows) != 1 || len(rows[0].Drift) != 1 || rows[0].Drift[0] != "AGENTS.nix" {
		t.Fatalf("json row lost drift: %+v", rows)
	}

	_, stdout, _ = run("live", "--format", "text")
	if !strings.Contains(stdout, "drift: AGENTS.nix") {
		t.Fatalf("text row does not name the drifted path: %q", stdout)
	}
}

// --- --q free-text filter ----------------------------------------------------

// The file list is part of the search: the lane that went looking for AGENTS.nix
// after the 2026-11-29 collision had it in files_changed and nowhere else, so a
// filter over prose alone answers "no turns" to the one question that matters.
func TestListQueryTextFindsAFileTheTurnOnlyEdited(t *testing.T) {
	turn := Turn{
		ID: "764e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c115", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "other-lane", Kind: "turn", Subject: "nixconfig:lumi-lane",
		Action: "claim: hosts/lumi", Outcome: "in_progress",
		Claims: []string{"hosts/lumi"}, FilesChanged: []string{"AGENTS.nix"},
	}
	shim := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{turn}}}
	_, run := newHarness(t, shim)

	code, stdout, stderr := run("list", "--q", "AGENTS.nix", "--format", "text", "--quiet")
	if code != 0 {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	if !strings.Contains(stdout, "nixconfig:lumi-lane") {
		t.Fatalf("the edited file did not match: %q", stdout)
	}
	if !shim.query.Has("limit") {
		t.Fatalf("the q filter never reached the shim as a filtered read: %v", shim.query)
	}
}

// Every token has to appear, and matching is case-insensitive: the flag's own
// description says so, and a filter that quietly ORs its words hides nothing.
func TestListQueryTextRequiresEveryWordCaseInsensitively(t *testing.T) {
	turn := Turn{
		ID: "864e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c116", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:freebuff-quota",
		Action: "quota window reset, lane resumed", Outcome: "in_progress",
	}
	shim := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{turn}}}
	_, run := newHarness(t, shim)

	if code, _, stderr := run("list", "--q", "FREEBUFF Quota", "--quiet"); code != 0 {
		t.Fatalf("case-insensitive match failed: exit %d %s", code, stderr)
	}
	code, stdout, _ := run("list", "--q", "freebuff nosuchtoken", "--format", "text", "--quiet")
	if code != 0 {
		t.Fatalf("a no-match query is not an error: exit %d", code)
	}
	if !strings.Contains(stdout, "no turns") {
		t.Fatalf("a partial match was rendered: %q", stdout)
	}
}

// "--q" ranks: a subject hit outranks a rationale aside, or the answer to "which
// turn is this" is whichever happened last.
func TestListQueryTextRanksSubjectHitsFirst(t *testing.T) {
	aside := "freebuff was mentioned in passing"
	older := Turn{
		ID: "964e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c117", TS: time.Now().Add(-2 * time.Hour).UTC().Format(time.RFC3339),
		Source: "lane-a", Kind: "turn", Subject: "nixconfig:freebuff-quota",
		Action: "quota reset", Outcome: "in_progress",
	}
	newer := Turn{
		ID: "a64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c118", TS: time.Now().Add(-time.Hour).UTC().Format(time.RFC3339),
		Source: "lane-b", Kind: "turn", Subject: "nixconfig:something-else",
		Action: "unrelated landing", Outcome: "in_progress", Rationale: &aside,
	}
	shim := &fakeShim{page: Page{Count: 2, Scanned: 2, Events: []Turn{newer, older}}}
	_, run := newHarness(t, shim)

	_, stdout, _ := run("list", "--q", "freebuff", "--format", "text", "--quiet")
	first := strings.Index(stdout, "nixconfig:freebuff-quota")
	second := strings.Index(stdout, "nixconfig:something-else")
	if first < 0 || second < 0 {
		t.Fatalf("both turns should match: %q", stdout)
	}
	if first > second {
		t.Fatalf("a rationale hit outranked a subject hit: %q", stdout)
	}
}

// --- show --------------------------------------------------------------------

func TestShowAcceptsTheSubjectBeforeTheFlags(t *testing.T) {
	turn := Turn{
		ID: "b64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c119", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "lane", Kind: "turn", Subject: "nixconfig:same",
		Action: "landed the thing", Outcome: "done",
	}
	shim := &fakeShim{page: Page{Count: 1, Scanned: 1, Events: []Turn{turn}}}
	_, run := newHarness(t, shim)

	// The shape people type: the positional comes first and flag.Parse would stop
	// there, which is why runShow rotates it to the end.
	code, stdout, stderr := run("show", "nixconfig:same", "--limit", "2", "--format", "text")
	if code != 0 {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	if !strings.Contains(stdout, "landed the thing") {
		t.Fatalf("show did not render the turn: %q", stdout)
	}
	if got := shim.query.Get("subject"); got != "nixconfig:same" {
		t.Fatalf("subject forwarded as %q", got)
	}
	if got := shim.query.Get("limit"); got != "2" {
		t.Fatalf("limit forwarded as %q, want 2", got)
	}
}

func TestShowRequiresExactlyOneSubject(t *testing.T) {
	shim := &fakeShim{}
	_, run := newHarness(t, shim)

	if code, _, stderr := run("show"); code != 2 {
		t.Fatalf("no subject exit %d, want 2 (%s)", code, stderr)
	}
	if code, _, stderr := run("show", "a:x", "b:y"); code != 2 {
		t.Fatalf("two subjects exit %d, want 2 (%s)", code, stderr)
	}
	if len(shim.query) != 0 {
		t.Fatalf("a bad invocation still reached the shim: %v", shim.query)
	}
}

func TestShowRejectsAnUnknownFormat(t *testing.T) {
	shim := &fakeShim{}
	_, run := newHarness(t, shim)
	code, _, stderr := run("show", "nixconfig:same", "--format", "yaml")
	if code != 2 {
		t.Fatalf("exit %d, want 2 (%s)", code, stderr)
	}
}

// A subject the log has never seen is an empty page, not a failure: show answers
// 0 with "no turns" so a reader can tell "nothing happened" from "the endpoint
// is down" (which is exit 2).
func TestShowWithNoMatchesIsNotAFailure(t *testing.T) {
	shim := &fakeShim{page: Page{Count: 0, Scanned: 1, Events: nil}}
	_, run := newHarness(t, shim)
	code, stdout, stderr := run("show", "nixconfig:never-happened", "--format", "text")
	if code != 0 {
		t.Fatalf("exit %d, want 0 (%s)", code, stderr)
	}
	if !strings.Contains(stdout, "no turns") {
		t.Fatalf("empty page rendered as %q", stdout)
	}
}

// --source is a display filter. Sent to the shim it narrows the events the
// liveness rule reads, so a lane closed by another agent (the steward, xs-reap,
// hermes) reads back as in_progress through its owner's own filter and the owner
// re-issues the order. scripts/task/xs-turn-list.sh records the measurement
// (2026-12-02: four route rows, one checkout) and this pins the Go side to it.
func TestListSourceIsADisplayFilterNotAReadFilter(t *testing.T) {
	owner := Turn{
		ID: "c64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c120", TS: time.Now().Add(-time.Hour).UTC().Format(time.RFC3339),
		Source: "tmux-pane-steward", Kind: "turn", Subject: "nixconfig:appflow-queue",
		Action: "claim: draining the queue", Outcome: "in_progress",
	}
	closer := Turn{
		ID: "d64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c121", TS: time.Now().UTC().Format(time.RFC3339),
		Source: "devin", Kind: "turn", Subject: "nixconfig:appflow-queue",
		Action: "done: the row was closed with evidence", Outcome: "done",
	}
	shim := &fakeShim{page: Page{Count: 2, Scanned: 2, Events: []Turn{closer, owner}}}
	_, run := newHarness(t, shim)

	code, stdout, stderr := run("list", "--subject", "nixconfig:appflow-queue", "--source", "tmux-pane-steward", "--format", "text", "--quiet")
	if code != 0 {
		t.Fatalf("a lane closed by another agent read as live: exit %d (%s)%s", code, stderr, stdout)
	}
	if got := shim.query.Get("source"); got != "" {
		t.Fatalf("source was sent as a read filter: %q", got)
	}
	if !strings.Contains(stdout, "tmux-pane-steward") {
		t.Fatalf("the display filter dropped the owner's own rows: %q", stdout)
	}
}

// A display filter over a shallow read answers "no turns" for work that exists:
// the shell model reads `scan` events and treats --limit as display only.
func TestListQueryReadsDeeperThanTheDisplayLimit(t *testing.T) {
	events := make([]Turn, 0, 200)
	for i := 0; i < 200; i++ {
		turn := Turn{
			ID: fmt.Sprintf("e64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c%03d", i), TS: time.Now().Add(-time.Duration(i) * time.Minute).UTC().Format(time.RFC3339),
			Source: "lane", Kind: "turn", Subject: fmt.Sprintf("nixconfig:row-%03d", i),
			Action: "ordinary work", Outcome: "done",
		}
		if i == 60 {
			turn.Action = "this one mentions the needle"
		}
		events = append(events, turn)
	}
	shim := &fakeShim{
		page: Page{Count: 20, Scanned: 20, Events: events[:20]}, // what a limit=20 read answers
		wide: &Page{Count: 200, Scanned: 200, Events: events},   // what a limit=200 read answers
	}
	_, run := newHarness(t, shim)

	code, stdout, stderr := run("list", "--q", "needle", "--format", "text", "--quiet")
	if code != 0 {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	if !strings.Contains(stdout, "row-060") {
		t.Fatalf("a match 60 rows back was not read: %q", stdout)
	}
	if got := shim.query.Get("limit"); got != "200" {
		t.Fatalf("the deep read asked for limit=%q, want 200", got)
	}
}

// The deep read must not turn into a deep display: --limit still caps the page.
func TestListDisplayLimitCapsAFilteredRead(t *testing.T) {
	events := make([]Turn, 0, 30)
	for i := 0; i < 30; i++ {
		events = append(events, Turn{
			ID: fmt.Sprintf("f64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c%03d", i), TS: time.Now().Add(-time.Duration(i) * time.Minute).UTC().Format(time.RFC3339),
			Source: "lane", Kind: "turn", Subject: fmt.Sprintf("nixconfig:hit-%03d", i),
			Action: "needle in every row", Outcome: "done",
		})
	}
	shim := &fakeShim{
		page: Page{Count: 30, Scanned: 30, Events: events},
		wide: &Page{Count: 30, Scanned: 30, Events: events},
	}
	_, run := newHarness(t, shim)

	_, stdout, _ := run("list", "--q", "needle", "--limit", "5", "--format", "text", "--quiet")
	if got := strings.Count(stdout, "nixconfig:hit-"); got != 5 {
		t.Fatalf("rendered %d rows, want 5:\n%s", got, stdout)
	}
}

// --- rejected entries --------------------------------------------------------

// refusedShim answers 4xx for one subject and stores everything else.
func refusedShim(t *testing.T, refuse string) (*httptest.Server, *[]string) {
	t.Helper()
	var mu sync.Mutex
	var stored []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var turn Turn
		_ = json.NewDecoder(r.Body).Decode(&turn)
		if turn.Subject == refuse {
			w.WriteHeader(http.StatusBadRequest)
			fmt.Fprint(w, `{"error":"outcome must be done, in_progress, blocked or failed"}`)
			return
		}
		mu.Lock()
		stored = append(stored, turn.Subject)
		mu.Unlock()
		w.WriteHeader(http.StatusCreated)
		fmt.Fprintf(w, `{"id":"frame-%s","client_uuid":%q,"duplicate":false}`, turn.ID, turn.ID)
	}))
	t.Cleanup(server.Close)
	return server, &stored
}

func queuedTurn(id, subject string) Turn {
	return Turn{ID: id, TS: time.Now().UTC().Format(time.RFC3339), Source: "lane",
		Kind: "turn", Subject: subject, Action: "queued work", Outcome: "done"}
}

// A 4xx is a permanent refusal, so the body moves to queue.rejected.jsonl — once.
// A second drain must not re-attempt it, duplicate it, or lose it.
func TestQueueRejectedEntryIsMovedAsideExactlyOnce(t *testing.T) {
	q := Queue{Dir: t.TempDir()}
	bad := queuedTurn("764e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c201", "nixconfig:refused")
	good := queuedTurn("764e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c202", "nixconfig:accepted")
	for _, turn := range []Turn{bad, good} {
		if err := q.Append(turn); err != nil {
			t.Fatal(err)
		}
	}
	server, stored := refusedShim(t, bad.Subject)
	client := &Client{BaseURL: server.URL, Token: "t"}

	result, err := q.Replay(context.Background(), client)
	if err != nil {
		t.Fatalf("replay: %v", err)
	}
	if result.Stored != 1 || len(result.Rejected) != 1 {
		t.Fatalf("stored %d rejected %d, want 1 and 1", result.Stored, len(result.Rejected))
	}
	if len(*stored) != 1 || (*stored)[0] != good.Subject {
		t.Fatalf("the accepted entry did not land alone: %v", *stored)
	}
	entries, _ := q.Load()
	if len(entries) != 0 {
		t.Fatalf("queue still holds %+v", entries)
	}
	rejected, err := q.RejectedDepth()
	if err != nil || rejected != 1 {
		t.Fatalf("rejected depth %d err %v, want 1", rejected, err)
	}

	// Draining again must not touch the refusal a second time.
	if _, err := q.Replay(context.Background(), client); err != nil {
		t.Fatalf("second replay: %v", err)
	}
	if again, _ := q.RejectedDepth(); again != 1 {
		t.Fatalf("the refusal was duplicated: depth %d", again)
	}
	if len(*stored) != 1 {
		t.Fatalf("a second drain re-posted: %v", *stored)
	}
}

// One refused entry must not take the queue behind it down with it.
func TestQueueRejectionKeepsTheEntriesBehindIt(t *testing.T) {
	q := Queue{Dir: t.TempDir()}
	bad := queuedTurn("864e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c203", "nixconfig:refused")
	next := queuedTurn("864e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c204", "nixconfig:after-1")
	last := queuedTurn("864e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c205", "nixconfig:after-2")
	for _, turn := range []Turn{bad, next, last} {
		if err := q.Append(turn); err != nil {
			t.Fatal(err)
		}
	}
	server, stored := refusedShim(t, bad.Subject)
	if _, err := q.Replay(context.Background(), &Client{BaseURL: server.URL, Token: "t"}); err != nil {
		t.Fatalf("replay: %v", err)
	}
	if len(*stored) != 2 || (*stored)[0] != next.Subject || (*stored)[1] != last.Subject {
		t.Fatalf("entries behind the refusal were lost or reordered: %v", *stored)
	}
	entries, _ := q.Load()
	if len(entries) != 0 {
		t.Fatalf("queue still holds %+v", entries)
	}
}

// Durability: the refusal is written down before the queue stops mentioning it.
// Here the rejected file cannot be written, so the entry must stay queued rather
// than vanish from both places.
func TestQueueKeepsTheBodyWhenTheRejectedFileCannotBeWritten(t *testing.T) {
	q := Queue{Dir: t.TempDir()}
	bad := queuedTurn("964e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c206", "nixconfig:refused")
	if err := q.Append(bad); err != nil {
		t.Fatal(err)
	}
	// A directory where the rejected file belongs: OpenFile fails, nothing else does.
	if err := os.MkdirAll(q.RejectedPath(), 0o700); err != nil {
		t.Fatal(err)
	}
	server, _ := refusedShim(t, bad.Subject)
	if _, err := q.Replay(context.Background(), &Client{BaseURL: server.URL, Token: "t"}); err == nil {
		t.Fatal("replay reported success while the refusal could not be recorded")
	}
	entries, err := q.Load()
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 || entries[0].ID != bad.ID {
		t.Fatalf("the refused body was dropped instead of kept: %+v", entries)
	}
}

// Refusals are a ledger hole, so `queue` counts them instead of leaving the file
// to be remembered. An empty queue with refusals behind it is not a clean state.
func TestQueueCommandReportsRejectedDepth(t *testing.T) {
	state := t.TempDir()
	t.Setenv("XDG_STATE_HOME", state)
	q := DefaultQueue()
	bad := queuedTurn("a64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c207", "nixconfig:refused")
	if err := q.Append(bad); err != nil {
		t.Fatal(err)
	}
	server, _ := refusedShim(t, bad.Subject)
	if _, err := q.Replay(context.Background(), &Client{BaseURL: server.URL, Token: "t"}); err != nil {
		t.Fatalf("replay: %v", err)
	}

	var stdout, stderr bytes.Buffer
	if code := Run([]string{"queue", "--json"}, &stdout, &stderr); code != 0 {
		t.Fatalf("queue --json exit %d: %s", code, stderr.String())
	}
	var payload struct {
		Depth    int    `json:"depth"`
		Rejected int    `json:"rejected"`
		Path     string `json:"rejected_path"`
	}
	if err := json.Unmarshal(stdout.Bytes(), &payload); err != nil {
		t.Fatalf("queue json: %v", err)
	}
	if payload.Depth != 0 || payload.Rejected != 1 || payload.Path != q.RejectedPath() {
		t.Fatalf("payload %+v", payload)
	}

	stdout.Reset()
	stderr.Reset()
	if code := Run([]string{"queue"}, &stdout, &stderr); code != 0 {
		t.Fatalf("queue exit %d: %s", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "rejected 1") {
		t.Fatalf("an empty queue with a refusal read as clean: %q", stdout.String())
	}
}

// --- post schema edges -------------------------------------------------------

// The client UUID is the shim's dedup key and the ledger compares timestamps
// lexicographically, so the body carries one spelling of each: a lower-case UUID
// and a UTC timestamp. A caller passing either in another form must not be able
// to create a second row or an entry that reads hours out of order.
func TestPostNormalizesTheIDAndTheTimestamp(t *testing.T) {
	shim := &fakeShim{}
	_, run := newHarness(t, shim)

	code, _, stderr := run("post",
		"--subject", "nixconfig:edges",
		"--action", "normalize the edges",
		"--id", "B64E1B2A-4D8D-4A1F-9B4F-9F4EB1A4C301",
		"--ts", "2026-12-13T18:00:00+02:00",
		"--source", "vera-free-pi")
	if code != 0 {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	if len(shim.posts) != 1 {
		t.Fatalf("shim saw %d posts", len(shim.posts))
	}
	got := shim.posts[0]
	if got.ID != "b64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c301" {
		t.Fatalf("id kept its case: %q", got.ID)
	}
	if got.TS != "2026-12-13T16:00:00Z" {
		t.Fatalf("ts is not UTC: %q", got.TS)
	}
}

// One table for the edges validateTurn exists to stop, because the failure mode
// is a round trip and a shim rejection that reads like the endpoint's fault.
func TestValidateRejectsTheSchemaEdges(t *testing.T) {
	rationale := strings.Repeat("r", 1001)
	longSubject := strings.Repeat("s", 201)
	longAction := strings.Repeat("a", 501)
	manyFiles := make([]string, 101)
	for i := range manyFiles {
		manyFiles[i] = fmt.Sprintf("file-%d", i)
	}
	base := Turn{
		ID: "c64e1b2a-4d8d-4a1f-9b4f-9f4eb1a4c302", TS: "2026-12-13T16:00:00Z", Source: "vera-free-pi",
		Kind: "turn", Subject: "nixconfig:edges", Action: "a", Outcome: "done",
	}
	cases := []struct {
		name string
		edit func(*Turn)
		want string
	}{
		{"id is not a UUID", func(x *Turn) { x.ID = "not-a-uuid" }, "id must be a UUID"},
		{"ts without a zone", func(x *Turn) { x.TS = "2026-12-13T16:00:00" }, "RFC 3339"},
		{"kind is not turn", func(x *Turn) { x.Kind = "note" }, "kind must be turn"},
		{"source has a space", func(x *Turn) { x.Source = "vera free-pi" }, "source must be"},
		{"subject is empty", func(x *Turn) { x.Subject = "" }, "--subject is required"},
		{"subject is too long", func(x *Turn) { x.Subject = longSubject }, "longer than 200"},
		{"action is empty", func(x *Turn) { x.Action = "" }, "--action is required"},
		{"action is too long", func(x *Turn) { x.Action = longAction }, "longer than 500"},
		{"rationale is too long", func(x *Turn) { x.Rationale = &rationale }, "longer than 1000"},
		{"outcome is not a verb", func(x *Turn) { x.Outcome = "finished" }, "outcome must be"},
		{"blocked without a note", func(x *Turn) { x.Outcome = "blocked" }, "needs a one-line note"},
		{"failed without a note", func(x *Turn) { x.Outcome = "failed" }, "needs a one-line note"},
		{"blocked with a blank note", func(x *Turn) { x.Outcome = "blocked:   " }, "needs a one-line note"},
		{"uppercase commit", func(x *Turn) { x.Commits = []string{"AA2D44E0"} }, "lowercase hex"},
		{"seven is a commit, six is not", func(x *Turn) { x.Commits = []string{"aa2d44"} }, "lowercase hex"},
		{"too many list entries", func(x *Turn) { x.FilesChanged = manyFiles }, "more than 100"},
		{"list entry too long", func(x *Turn) { x.Claims = []string{strings.Repeat("c", 301)} }, "longer than 300"},
	}
	for _, tc := range cases {
		turn := base
		tc.edit(&turn)
		err := validateTurn(turn)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("%s: err %v, want %q", tc.name, err, tc.want)
		}
	}

	// The passing case, so the table cannot pass by rejecting everything.
	ok := base
	ok.Commits = []string{"aa2d44e0"}
	ok.Outcome = "blocked: waiting on the operator"
	if err := validateTurn(ok); err != nil {
		t.Fatalf("a valid turn was rejected: %v", err)
	}
}
