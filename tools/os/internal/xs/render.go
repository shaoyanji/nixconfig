package xs

import (
	"encoding/json"
	"fmt"
	"io"
	"strings"
	"time"
)

// Formats: `toon` is the compact agent shape, `text` is for a person, `json`
// carries the whole model. One renderer, three shapes, as the shell task has.
const (
	FormatTOON = "toon"
	FormatText = "text"
	FormatJSON = "json"
)

func validFormat(format string) bool {
	switch format {
	case FormatTOON, FormatText, FormatJSON:
		return true
	}
	return false
}

func renderTurns(w io.Writer, page *Page, format string) error {
	if format == FormatJSON {
		encoder := json.NewEncoder(w)
		encoder.SetIndent("", "  ")
		return encoder.Encode(page)
	}
	if page == nil || len(page.Events) == 0 {
		fmt.Fprintln(w, "no turns")
		return nil
	}
	for _, turn := range page.Events {
		if format == FormatText {
			fmt.Fprintf(w, "%s  %s  %s  %s\n", turn.TS, turn.Source, turn.Outcome, turn.Subject)
			fmt.Fprintf(w, "  %s\n", turn.Action)
			if turn.Rationale != nil && *turn.Rationale != "" {
				fmt.Fprintf(w, "  why: %s\n", *turn.Rationale)
			}
		} else {
			fmt.Fprintf(w, "turn %s %s %s %s", turn.TS, turn.Source, turn.Outcome, turn.Subject)
			if len(turn.Claims) > 0 {
				fmt.Fprintf(w, " claims=%s", strings.Join(turn.Claims, ","))
			}
			fmt.Fprintln(w)
			fmt.Fprintf(w, "  %s\n", turn.Action)
			if turn.Rationale != nil && *turn.Rationale != "" {
				fmt.Fprintf(w, "  why: %s\n", *turn.Rationale)
			}
		}
	}
	return nil
}

func renderLive(w io.Writer, rows []Live, now time.Time, format string) error {
	if format == FormatJSON {
		encoder := json.NewEncoder(w)
		encoder.SetIndent("", "  ")
		return encoder.Encode(rows)
	}
	if len(rows) == 0 {
		fmt.Fprintln(w, "no live claims")
		return nil
	}
	for _, row := range rows {
		state := "live"
		if row.Stale {
			state = "stale"
		}
		age := "?"
		if at := row.Turn.Time(); !at.IsZero() {
			age = roughAge(now.Sub(at))
		}
		if format == FormatText {
			fmt.Fprintf(w, "%s  %s  %s  %s  %s  (%s)\n", state, age, row.Subject, row.Turn.Outcome, row.Turn.Source, strings.Join(row.Turn.Claims, ", "))
			if len(row.Drift) > 0 {
				fmt.Fprintf(w, "  drift: %s edited outside its claim\n", strings.Join(row.Drift, ", "))
			}
			fmt.Fprintf(w, "  %s\n", row.Turn.Action)
		} else {
			fmt.Fprintf(w, "%s %s %s %s %s", state, age, row.Subject, row.Turn.Outcome, row.Turn.Source)
			if len(row.Turn.Claims) > 0 {
				fmt.Fprintf(w, " claims=%s", strings.Join(row.Turn.Claims, ","))
			}
			if len(row.Drift) > 0 {
				fmt.Fprintf(w, " drift=%s", strings.Join(row.Drift, ","))
			}
			fmt.Fprintln(w)
			fmt.Fprintf(w, "  %s\n", row.Turn.Action)
		}
	}
	return nil
}

func roughAge(d time.Duration) string {
	if d < 0 {
		d = 0
	}
	switch {
	case d < time.Minute:
		return fmt.Sprintf("%ds", int(d.Seconds()))
	case d < time.Hour:
		return fmt.Sprintf("%dm", int(d.Minutes()))
	case d < 48*time.Hour:
		return fmt.Sprintf("%.1fh", d.Hours())
	default:
		return fmt.Sprintf("%.0fd", d.Hours()/24)
	}
}
