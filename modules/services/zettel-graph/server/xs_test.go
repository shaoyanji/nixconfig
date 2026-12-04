package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestBearerAuthAndXSClaimConflict(t *testing.T) {
	tmp := t.TempDir()
	tokFile := filepath.Join(tmp, "tok-devin")
	if err := os.WriteFile(tokFile, []byte("secret-devin-123\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	var postedTurns []map[string]any
	xsSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer secret-devin-123" {
			w.WriteHeader(401)
			return
		}
		if r.Method == "GET" && r.URL.Path == "/v1/events" {
			_ = json.NewEncoder(w).Encode(map[string]any{
				"events": []map[string]any{
					{
						"ts":      "2026-12-02T10:00:00Z",
						"source":  "freebuff",
						"subject": "obsidian:contended-note",
						"outcome": "in_progress",
						"claims":  []string{"zettels/contended.md"},
					},
					{
						"ts":      "2026-12-02T09:00:00Z",
						"source":  "steward",
						"subject": "obsidian:closed-note",
						"outcome": "done",
						"claims":  []string{"zettels/free.md"},
					},
				},
			})
			return
		}
		if r.Method == "POST" && r.URL.Path == "/v1/events" {
			var body map[string]any
			_ = json.NewDecoder(r.Body).Decode(&body)
			postedTurns = append(postedTurns, body)
			w.WriteHeader(201)
			_, _ = w.Write([]byte(`{"id":"frame-1"}`))
			return
		}
		w.WriteHeader(404)
	}))
	defer xsSrv.Close()

	vault := filepath.Join(tmp, "vault")
	www := filepath.Join(tmp, "www")
	_ = os.MkdirAll(filepath.Join(vault, "zettels"), 0o755)
	_ = os.MkdirAll(www, 0o755)
	_ = os.WriteFile(filepath.Join(vault, "zettels", "contended.md"), []byte("old\n"), 0o644)
	_ = os.WriteFile(filepath.Join(vault, "zettels", "free.md"), []byte("old\n"), 0o644)

	tokens, err := loadTokens("agent-turns-token-devin=" + tokFile)
	if err != nil {
		t.Fatal(err)
	}
	s := &server{
		cfg: config{
			www: www, vault: vault, python: "python3", git: "git",
			ref: "main", origin: "https://delphi.ts.net:8453",
			xsURL: xsSrv.URL, commit: false, push: false,
		},
		tokens: tokens,
	}

	// 1. Bad bearer token -> 401
	req := httptest.NewRequest("PUT", "/api/note/zettels/free", strings.NewReader(`{"text":"new"}`))
	req.Header.Set("Authorization", "Bearer wrong")
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	s.ServeHTTP(rec, req)
	if rec.Code != 401 {
		t.Fatalf("expected 401 for bad bearer, got %d: %s", rec.Code, rec.Body.String())
	}

	// 2. Contended path with different subject -> 409
	req2 := httptest.NewRequest("PUT", "/api/note/zettels/contended", strings.NewReader(`{"text":"new"}`))
	req2.Header.Set("Authorization", "Bearer secret-devin-123")
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("X-Turn-Subject", "obsidian:my-other-task")
	rec2 := httptest.NewRecorder()
	s.ServeHTTP(rec2, req2)
	if rec2.Code != 409 {
		t.Fatalf("expected 409 for contended path, got %d: %s", rec2.Code, rec2.Body.String())
	}
	if !strings.Contains(rec2.Body.String(), "freebuff") {
		t.Fatalf("expected owning source in 409 body, got: %s", rec2.Body.String())
	}

	// 3. Same subject but different author -> still 409; same subject AND owning token -> passes
	if err := s.checkXSClaim("secret-devin-123", "agent-turns-token-devin", "zettels/contended.md", "obsidian:contended-note"); err == nil {
		t.Fatalf("expected different author with matching subject to be rejected")
	}
	if err := s.checkXSClaim("secret-devin-123", "agent-turns-token-freebuff", "zettels/contended.md", "obsidian:contended-note"); err != nil {
		t.Fatalf("expected owning token secret name to match agent source, got %v", err)
	}

	// 4. Closed claim -> claim check passes
	if err := s.checkXSClaim("secret-devin-123", "agent-turns-token-devin", "zettels/free.md", "obsidian:other"); err != nil {
		t.Fatalf("expected done claim to pass, got %v", err)
	}

	// 5. postXSTurn sends valid done frame
	s.postXSTurn("secret-devin-123", "agent-turns-token-devin", "obsidian:test-1", "created note", "zettels/free.md", "abc1234")
	if len(postedTurns) != 1 || postedTurns[0]["outcome"] != "done" || postedTurns[0]["source"] != "agent-turns-token-devin" {
		t.Fatalf("unexpected posted turns: %+v", postedTurns)
	}
}

func TestHandleContextRequiresQuery(t *testing.T) {
	s := &server{cfg: config{www: t.TempDir(), vault: t.TempDir(), python: "python3"}}
	req := httptest.NewRequest("GET", "/api/context", nil)
	rec := httptest.NewRecorder()
	s.ServeHTTP(rec, req)
	if rec.Code != 400 {
		t.Fatalf("expected 400 when q missing, got %d", rec.Code)
	}
}
