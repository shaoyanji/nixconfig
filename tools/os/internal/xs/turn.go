// Package xs is the fleet turn-log client: read the coordination ledger, decide
// what is live, and post one resumable summary. It is the Go home of the logic
// that scripts/task/xs-turn-list.sh and xs-turn-post.sh grew first.
//
// The JSON shape is the shim's, never a second one: one turn is exactly the
// field set in docs/agent-turns.md, and a GET answers
// {"count","scanned","truncated","events"}. Keeping the client on that schema is
// what lets a queued post replay later and land on the same dedup UUID.
package xs

import (
	"sort"
	"strings"
	"time"
)

// Turn is one appended entry. Optional fields are pointers/omitted so the body
// carries a real null (the shim refuses "" on base_commit and branch).
type Turn struct {
	ID           string   `json:"id"`
	TS           string   `json:"ts"`
	Source       string   `json:"source"`
	Kind         string   `json:"kind"`
	Subject      string   `json:"subject"`
	Action       string   `json:"action"`
	Rationale    *string  `json:"rationale"`
	BaseCommit   *string  `json:"base_commit"`
	Branch       *string  `json:"branch"`
	FilesChanged []string `json:"files_changed"`
	Commits      []string `json:"commits"`
	Claims       []string `json:"claims"`
	Outcome      string   `json:"outcome"`
	Frame        string   `json:"_frame,omitempty"`
}

// Page is the shim's read envelope. Scanned is how many frames the filter had
// to read; Truncated says older matches may exist beyond it.
type Page struct {
	Count     int    `json:"count"`
	Scanned   int    `json:"scanned"`
	Truncated bool   `json:"truncated"`
	Events    []Turn `json:"events"`
}

// PostResult is the append answer: 201 carries a fresh frame, 200 means the
// client UUID was already stored (a safe retry).
type PostResult struct {
	ID         string `json:"id"`
	ClientUUID string `json:"client_uuid"`
	Duplicate  bool   `json:"duplicate"`
}

// Head is the outcome word before any ": why" note.
func (t Turn) Head() string {
	head, _, _ := strings.Cut(t.Outcome, ":")
	return head
}

// Unresolved is the protocol's definition of open work: in_progress, blocked and
// failed all stay live until a newer done lands on the same subject. A blocked
// entry is not a preference; it is a claim that the next step cannot start.
func (t Turn) Unresolved() bool {
	switch t.Head() {
	case "in_progress", "blocked", "failed":
		return true
	}
	return false
}

// Time parses TS, returning the zero time when the log carries a bad value.
func (t Turn) Time() time.Time {
	parsed, err := time.Parse(time.RFC3339, t.TS)
	if err != nil {
		return time.Time{}
	}
	return parsed
}

// Live is one subject's verdict: its newest turn plus whether that turn has been
// silent long enough that the lane is presumed crashed, plus the paths it edited
// outside its own claims.
type Live struct {
	Subject string   `json:"subject"`
	Turn    Turn     `json:"turn"`
	Stale   bool     `json:"stale"`
	Drift   []string `json:"drift"`
}

// LiveStates returns one row per unresolved subject, newest first. Liveness is
// decided by the newest entry per subject, exactly as xs-turn-query.jq does:
// an in_progress that a later done superseded is closed. Input order is not
// trusted; ties fall back to the frame order the shim returned.
func LiveStates(events []Turn, staleAfter time.Duration, now time.Time) []Live {
	ordered := make([]Turn, len(events))
	copy(ordered, events)
	sort.SliceStable(ordered, func(i, j int) bool {
		return ordered[i].Time().After(ordered[j].Time())
	})

	seen := make(map[string]bool, len(ordered))
	live := make([]Live, 0, len(ordered))
	for _, event := range ordered {
		if seen[event.Subject] {
			continue
		}
		seen[event.Subject] = true
		if !event.Unresolved() {
			continue
		}
		stale := false
		if staleAfter > 0 {
			if at := event.Time(); !at.IsZero() {
				stale = now.Sub(at) > staleAfter
			}
		}
		live = append(live, Live{Subject: event.Subject, Turn: event, Stale: stale, Drift: event.Drift()})
	}
	return live
}

// NewestPerSource is the roster's join: one newest turn per agent, done turns
// included. It is the second reading of the same page, not a second request.
func NewestPerSource(events []Turn) []Turn {
	ordered := make([]Turn, len(events))
	copy(ordered, events)
	sort.SliceStable(ordered, func(i, j int) bool {
		return ordered[i].Time().After(ordered[j].Time())
	})
	seen := make(map[string]bool, len(ordered))
	newest := make([]Turn, 0, len(ordered))
	for _, event := range ordered {
		if seen[event.Source] {
			continue
		}
		seen[event.Source] = true
		newest = append(newest, event)
	}
	return newest
}

// Overlap is the claim rule the list task enforces: either area contains the
// other, so a claim on scripts/task matches a change to scripts/task/xs-turn.jq.
// Empty strings never overlap.
func Overlap(a, b string) bool {
	a, b = strings.TrimSpace(a), strings.TrimSpace(b)
	if a == "" || b == "" {
		return false
	}
	return a == b || strings.Contains(a, b) || strings.Contains(b, a)
}

// Area is everything a live lane can collide on: the paths it claimed plus the
// paths it edited. scripts/task/xs-turn-query.jq defines the same union
// (area($e) = claims + files_changed) because of the 2026-11-29 incident — a
// lane claimed hosts/lumi and committed AGENTS.nix, and a gate that compared
// claims alone called the second lane's CLAIM=AGENTS.nix clear, so two commits
// landed 49 s apart and the second rebased into an add/add conflict.
func (t Turn) Area() []string {
	area := make([]string, 0, len(t.Claims)+len(t.FilesChanged))
	area = append(area, t.Claims...)
	area = append(area, t.FilesChanged...)
	return area
}

// Drift is a claim that no longer describes the work: the edited paths that none
// of the turn's claims covers, so the next lane's overlap test passes only by
// luck. It mirrors drift($e) in scripts/task/xs-turn-query.jq, the model
// checks:agents:xs-claims holds the fleet to — the same incident (a lane that
// claimed hosts/lumi and edited AGENTS.nix) is what makes both of them exist.
func (t Turn) Drift() []string {
	if len(t.FilesChanged) == 0 {
		return nil
	}
	var drift []string
	for _, edited := range t.FilesChanged {
		covered := false
		for _, held := range t.Claims {
			if Overlap(held, edited) {
				covered = true
				break
			}
		}
		if !covered {
			drift = append(drift, edited)
		}
	}
	return drift
}

// Collision reports the live claim that overlaps a subject or an area, if any.
// Stale claims are reported but do not collide: a crashed lane must not red the
// gate forever.
func Collision(live []Live, subject, claim string) (Live, bool) {
	for _, row := range live {
		if row.Stale {
			continue
		}
		if subject != "" && row.Subject == subject {
			return row, true
		}
		if claim != "" {
			for _, held := range row.Turn.Area() {
				if Overlap(held, claim) {
					return row, true
				}
			}
		}
	}
	return Live{}, false
}
