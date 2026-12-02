package main

import (
	"bytes"
	"crypto/rand"
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

type tokenEntry struct {
	name  string
	value string
}

// loadTokens parses `name=/path:name2=/path2` (same format as agent-turns-shim).
func loadTokens(spec string) ([]tokenEntry, error) {
	spec = strings.TrimSpace(spec)
	if spec == "" {
		return nil, nil
	}
	var out []tokenEntry
	for _, part := range strings.Split(spec, ":") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		name, filePath, ok := strings.Cut(part, "=")
		if !ok || strings.TrimSpace(name) == "" || strings.TrimSpace(filePath) == "" {
			return nil, fmt.Errorf("invalid token spec entry %q (expected name=/path)", part)
		}
		raw, err := os.ReadFile(strings.TrimSpace(filePath))
		if err != nil {
			return nil, fmt.Errorf("reading token %s: %w", name, err)
		}
		val := strings.TrimSpace(string(raw))
		if val == "" {
			return nil, fmt.Errorf("token %s is empty", name)
		}
		out = append(out, tokenEntry{name: strings.TrimSpace(name), value: val})
	}
	return out, nil
}

// matchToken returns (tokenName, rawToken, ok) using constant-time comparison.
func (s *server) matchToken(presented string) (string, string, bool) {
	presented = strings.TrimSpace(presented)
	if presented == "" || len(s.tokens) == 0 {
		return "", "", false
	}
	for _, t := range s.tokens {
		if subtle.ConstantTimeCompare([]byte(presented), []byte(t.value)) == 1 {
			return t.name, t.value, true
		}
	}
	return "", "", false
}

func claimsOverlap(claim, target string) bool {
	c := strings.TrimSuffix(strings.TrimSpace(claim), "/")
	t := strings.TrimSuffix(strings.TrimSpace(target), "/")
	if c == "" || t == "" {
		return false
	}
	return c == t || strings.HasPrefix(t, c+"/") || strings.HasPrefix(c, t+"/")
}

type xsEvent struct {
	TS           string   `json:"ts"`
	Source       string   `json:"source"`
	Subject      string   `json:"subject"`
	Outcome      string   `json:"outcome"`
	Claims       []string `json:"claims"`
	FilesChanged []string `json:"files_changed"`
}

func sourceMatchesAuthor(evSource, author string) bool {
	if evSource == "" || author == "" {
		return false
	}
	if evSource == author {
		return true
	}
	short := strings.TrimPrefix(author, "agent-turns-token-")
	return short != "" && short != author && evSource == short
}

// checkXSClaim queries the local xs shim for live obsidian claims overlapping targetPath.
func (s *server) checkXSClaim(bearer, author, targetPath, callerSubject string) error {
	if s.cfg.xsURL == "" || bearer == "" || targetPath == "" {
		return nil
	}
	url := strings.TrimRight(s.cfg.xsURL, "/") + "/v1/events?repo=obsidian&limit=50"
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return nil
	}
	req.Header.Set("Authorization", "Bearer "+bearer)
	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		log.Printf("zettel-graph: xs claim check skipped (%v)", err)
		return nil
	}
	defer resp.Body.Close()
	if resp.StatusCode == 401 || resp.StatusCode == 403 {
		return refuse(401, "xs rejected bearer token")
	}
	if resp.StatusCode != 200 {
		return nil
	}
	var payload struct {
		Events []xsEvent `json:"events"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&payload); err != nil {
		return nil
	}

	// Events arrive newest-first; newest entry per subject decides whether it is live.
	seen := map[string]bool{}
	for _, ev := range payload.Events {
		if ev.Subject == "" || seen[ev.Subject] {
			continue
		}
		seen[ev.Subject] = true
		if ev.Outcome == "done" {
			continue
		}
		if callerSubject != "" && ev.Subject == callerSubject && sourceMatchesAuthor(ev.Source, author) {
			continue
		}
		for _, c := range append(ev.Claims, ev.FilesChanged...) {
			if claimsOverlap(c, targetPath) {
				return refuse(409, "path %s is claimed by %s (%s, %s)", targetPath, ev.Source, ev.Subject, ev.Outcome)
			}
		}
	}
	return nil
}

func newUUIDv4() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

// postXSTurn records a completed vault write into the local xs store.
func (s *server) postXSTurn(bearer, source, subject, action, relPath, commitSHA string) {
	if s.cfg.xsURL == "" || bearer == "" {
		return
	}
	if subject == "" {
		subject = "obsidian:" + strings.TrimSuffix(strings.ReplaceAll(relPath, "/", "-"), ".md")
		if len(subject) > 80 {
			subject = subject[:80]
		}
	}
	commits := []string{}
	if commitSHA != "" {
		commits = append(commits, commitSHA)
	}
	body := map[string]any{
		"id":            newUUIDv4(),
		"ts":            time.Now().UTC().Format(time.RFC3339),
		"source":        source,
		"kind":          "turn",
		"subject":       subject,
		"action":        action,
		"rationale":     "recorded via zettel-graph autoconcurrent write API",
		"base_commit":   s.head(),
		"branch":        s.cfg.ref,
		"files_changed": []string{relPath},
		"commits":       commits,
		"outcome":       "done",
		"claims":        []string{relPath},
	}
	raw, err := json.Marshal(body)
	if err != nil {
		return
	}
	url := strings.TrimRight(s.cfg.xsURL, "/") + "/v1/events"
	req, err := http.NewRequest("POST", url, bytes.NewReader(raw))
	if err != nil {
		return
	}
	req.Header.Set("Authorization", "Bearer "+bearer)
	req.Header.Set("Content-Type", "application/json")
	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		log.Printf("zettel-graph: xs turn post failed (%v)", err)
		return
	}
	resp.Body.Close()
}
