package xs

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"regexp"
	"sort"
	"strings"
	"time"
)

const usageText = `os xs — the fleet turn log, read and written from one binary

usage:
  os xs list   [--repo R] [--subject S] [--source A] [--q WORDS]
               [--claim AREA] [--limit N] [--stale-days D | --stale-min N]
               [--format toon|text|json] [--quiet]
  os xs live   [--repo R] [--q WORDS] [--stale-days D | --stale-min N]
               [--format toon|text|json] [--with-agents] [--quiet]
  os xs show   <subject> [--limit N] [--format toon|text|json]
  os xs post   --subject S --action A [--outcome done|in_progress|blocked: why|failed: why]
               [--rationale TEXT] [--source AGENT] [--files A,B] [--commits A,B]
               [--claims A,B] [--base-commit HASH] [--branch NAME] [--dry-run]
  os xs queue  [--replay] [--json]
  os xs health

exit:
  list  0 nothing live for what was asked · 1 a live claim on --subject or --claim
  live  0 no live claims · 1 live claims (stale ones print but do not fail)
  post  0 stored or replayed · 2 bad input · 3 no token (body queued)
        4 transport (queued) · 5 the shim rejected the entry, nothing stored
  other 0 ok · 2 could not answer (no token, bad input, transport)

Endpoint: XS_TURNS_URL, default ` + DefaultURL + `
Token:    AGENT_TURNS_TOKEN, $AGENT_TURNS_TOKEN_FILE,
          ~/.config/agent-turns/token, ~/.config/fleet/env
`

// Main is the domain entry the umbrella cli calls.
func Main(args []string) {
	os.Exit(Run(args, os.Stdout, os.Stderr))
}

// Run keeps the exit code testable: no os.Exit inside the command bodies.
func Run(args []string, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		fmt.Fprint(stderr, usageText)
		return 2
	}
	switch args[0] {
	case "list":
		return runList(args[1:], stdout, stderr)
	case "live":
		return runLive(args[1:], stdout, stderr)
	case "show":
		return runShow(args[1:], stdout, stderr)
	case "post":
		return runPost(args[1:], stdout, stderr)
	case "queue":
		return runQueue(args[1:], stdout, stderr)
	case "health":
		return runHealth(args[1:], stdout, stderr)
	case "help", "-h", "--help":
		fmt.Fprint(stdout, usageText)
		return 0
	default:
		fmt.Fprintf(stderr, "os xs: unknown verb %q\n\n", args[0])
		fmt.Fprint(stderr, usageText)
		return 2
	}
}

// LiveReport is the --with-agents envelope: the read metadata, the unresolved
// subjects, and the newest turn per source, all from one GET.
type LiveReport struct {
	Count     int    `json:"count"`
	Scanned   int    `json:"scanned"`
	Truncated bool   `json:"truncated"`
	Live      []Live `json:"live"`
	Agents    []Turn `json:"agents"`
}

// staleWindow prefers the finer minute flag, because fleetpane's threshold is
// 45 minutes and a day-granularity flag cannot say that.
func staleWindow(days, minutes int) time.Duration {
	if minutes > 0 {
		return time.Duration(minutes) * time.Minute
	}
	if days > 0 {
		return time.Duration(days) * 24 * time.Hour
	}
	return 0
}

func newClient(token string) *Client {
	return &Client{BaseURL: ResolveURL(), Token: token}
}

func readClient(stderr io.Writer) (*Client, int) {
	token, err := ResolveToken()
	if err != nil {
		fmt.Fprintf(stderr, "os xs: %v\n", err)
		return nil, 2
	}
	return newClient(token), 0
}

func printPageSummary(w io.Writer, page *Page) {
	if page == nil {
		return
	}
	truncated := ""
	if page.Truncated {
		truncated = " (scan capped; older matches may exist)"
	}
	fmt.Fprintf(w, "xs: %d match(es), scanned %d%s\n", page.Count, page.Scanned, truncated)
}

func splitList(value string) []string {
	fields := strings.FieldsFunc(value, func(r rune) bool { return r == ',' || r == '\n' })
	out := make([]string, 0, len(fields))
	for _, field := range fields {
		if trimmed := strings.TrimSpace(field); trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}

// scanLimit is how far a filtered read reaches: the shell model's `scan` (200),
// which is also the shim's maximum page. A display filter over fewer events than
// this answers "no turns" for work that exists.
const scanLimit = 200

// weightedField is one column of the `--q` haystack and what a hit in it is
// worth, so ranking needs no second table beside the search.
type weightedField struct {
	weight int
	text   string
}

// queryFields is scripts/task/xs-turn-query.jq's `weighted` table, in the same
// order: subject 3; action, claims and the edited files 2; outcome, rationale
// and source 1. The file list is in the haystack for the reason it is in Area —
// the lane that searched for AGENTS.nix after the 2026-11-29 collision had it
// only in files_changed, and a filter that reads prose alone cannot find it.
func queryFields(turn Turn) []weightedField {
	rationale := ""
	if turn.Rationale != nil {
		rationale = *turn.Rationale
	}
	return []weightedField{
		{3, turn.Subject},
		{2, turn.Action},
		{2, strings.Join(turn.Claims, " ")},
		{2, strings.Join(turn.FilesChanged, " ")},
		{1, turn.Outcome},
		{1, rationale},
		{1, turn.Source},
	}
}

// queryScore is the `--q` filter and its rank at once, mirroring matches() and
// score() in the shell read model: every token must appear somewhere in the
// turn, and a field that mentions any token adds its weight, so a subject hit
// outranks an incidental rationale mention. Callers order by the score because
// "-q words" answers "which turn is this", not "what happened last".
func queryScore(turn Turn, words []string) (int, bool) {
	fields := queryFields(turn)
	if len(words) == 0 {
		return 0, true
	}
	lowered := make([]string, len(fields))
	haystack := make([]string, 0, len(fields))
	for i, field := range fields {
		lowered[i] = strings.ToLower(field.text)
		haystack = append(haystack, lowered[i])
	}
	joined := strings.Join(haystack, " ")
	for _, word := range words {
		if !strings.Contains(joined, strings.ToLower(word)) {
			return 0, false
		}
	}
	score := 0
	for i, field := range fields {
		if lowered[i] == "" {
			continue
		}
		for _, word := range words {
			if strings.Contains(lowered[i], strings.ToLower(word)) {
				score += field.weight
				break
			}
		}
	}
	return score, true
}

// --- list --------------------------------------------------------------------

func runList(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("xs list", flag.ContinueOnError)
	fs.SetOutput(stderr)
	repo := fs.String("repo", "", "subject prefix before the first ':'")
	subject := fs.String("subject", "", "exact subject")
	source := fs.String("source", "", "agent name")
	claim := fs.String("claim", "", "area you are about to touch (overlap verdict)")
	q := fs.String("q", "", "every word must appear; subject hits rank first")
	limit := fs.Int("limit", 20, "rows to display (1-200)")
	staleDays := fs.Int("stale-days", 7, "age at which an unresolved subject is stale")
	staleMin := fs.Int("stale-min", 0, "stale age in minutes; overrides --stale-days")
	format := fs.String("format", FormatTOON, "toon, text or json")
	quiet := fs.Bool("quiet", false, "no summary line on stderr")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if !validFormat(*format) {
		fmt.Fprintf(stderr, "os xs list: format must be toon, text or json\n")
		return 2
	}
	if *limit < 1 || *limit > 200 {
		fmt.Fprintf(stderr, "os xs list: --limit must be 1..200\n")
		return 2
	}
	client, code := readClient(stderr)
	if client == nil {
		return code
	}
	ctx := context.Background()

	words := strings.Fields(*q)
	// --q and --source are display filters, so the read has to be deep enough to
	// contain what they are looking for: the shell model reads `scan` events and
	// treats --limit as display only. Reading `--limit` events and filtering
	// those made an old turn unfindable — measured on the real ledger, "--q
	// follow-up" answered 0 rows at the default 20 and 3 at 200.
	readLimit := *limit
	if len(words) > 0 || *source != "" {
		readLimit = scanLimit
	}
	page, err := client.Events(ctx, Query{Repo: *repo, Subject: *subject, Limit: readLimit})
	if err != nil {
		fmt.Fprintf(stderr, "os xs list: %v\n", err)
		return 2
	}
	// The read, kept whole: the verdict below is a question about the log, and a
	// display filter that hid a close from it is how a closed lane read back as
	// live (--source on the owner's own rows). Display filters narrow what is
	// printed, never what liveness is decided on.
	read := page.Events
	if *source != "" {
		// A fresh slice, not page.Events[:0]: `read` above aliases that array and
		// in-place compaction would rewrite the log the verdict is about.
		kept := make([]Turn, 0, len(page.Events))
		for _, turn := range page.Events {
			if turn.Source == *source {
				kept = append(kept, turn)
			}
		}
		page.Events = kept
	}
	if len(words) > 0 {
		type scored struct {
			turn  Turn
			score int
		}
		kept := make([]scored, 0, len(page.Events))
		for _, turn := range page.Events {
			if score, ok := queryScore(turn, words); ok {
				kept = append(kept, scored{turn, score})
			}
		}
		// Same order as the model: score desc, then newest first, which is
		// sort_by(.score, .ts) | reverse on the shell side.
		sort.SliceStable(kept, func(i, j int) bool {
			if kept[i].score != kept[j].score {
				return kept[i].score > kept[j].score
			}
			return kept[i].turn.Time().After(kept[j].turn.Time())
		})
		page.Events = make([]Turn, len(kept))
		for i, row := range kept {
			page.Events[i] = row.turn
		}
	}
	// --limit is what a reader sees, not how far the read went, so it is applied
	// last: a display filter over a 200-event window can match more than a page.
	if len(page.Events) > *limit {
		page.Events = page.Events[:*limit]
	}

	if err := renderTurns(stdout, page, *format); err != nil {
		fmt.Fprintf(stderr, "os xs list: %v\n", err)
		return 2
	}
	if !*quiet && *format != FormatJSON {
		printPageSummary(stderr, page)
	}

	// A verdict only exists when the caller named the subject or the area. With
	// only --repo this lists other people's work and does not fail on it.
	if *subject == "" && *claim == "" {
		return 0
	}
	verdictEvents := read
	if *claim != "" {
		// A claim is checked against the log, not against the page that was
		// displayed: a page of 20 rows can miss a live claim further back.
		wide, err := client.Events(ctx, Query{Repo: *repo, Limit: scanLimit})
		if err != nil {
			fmt.Fprintf(stderr, "os xs list: verdict read failed: %v\n", err)
			return 2
		}
		verdictEvents = wide.Events
	}
	live := LiveStates(verdictEvents, staleWindow(*staleDays, *staleMin), time.Now())
	if collision, ok := Collision(live, *subject, *claim); ok {
		fmt.Fprintf(stderr, "xs: collision — %s is %s (%s), claimed %s\n",
			collision.Subject, collision.Turn.Outcome, collision.Turn.Source,
			strings.Join(collision.Turn.Claims, ", "))
		return 1
	}
	return 0
}

// --- live --------------------------------------------------------------------

func runLive(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("xs live", flag.ContinueOnError)
	fs.SetOutput(stderr)
	repo := fs.String("repo", "", "subject prefix before the first ':'")
	q := fs.String("q", "", "every word must appear")
	staleDays := fs.Int("stale-days", 7, "age at which an unresolved subject is stale")
	staleMin := fs.Int("stale-min", 0, "stale age in minutes; overrides --stale-days")
	format := fs.String("format", FormatTOON, "toon, text or json")
	withAgents := fs.Bool("with-agents", false, "JSON envelope: also the newest turn per source (one read)")
	quiet := fs.Bool("quiet", false, "no summary line on stderr")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if !validFormat(*format) {
		fmt.Fprintf(stderr, "os xs live: format must be toon, text or json\n")
		return 2
	}
	if *withAgents && *format != FormatJSON {
		fmt.Fprintln(stderr, "os xs live: --with-agents needs --format json")
		return 2
	}
	client, code := readClient(stderr)
	if client == nil {
		return code
	}
	page, err := client.Events(context.Background(), Query{Repo: *repo, Limit: 200})
	if err != nil {
		fmt.Fprintf(stderr, "os xs live: %v\n", err)
		return 2
	}
	words := strings.Fields(*q)
	rows := LiveStates(page.Events, staleWindow(*staleDays, *staleMin), time.Now())
	filtered := rows[:0]
	for _, row := range rows {
		if _, ok := queryScore(row.Turn, words); ok {
			filtered = append(filtered, row)
		}
	}
	rows = filtered
	if *withAgents {
		report := LiveReport{
			Count: page.Count, Scanned: page.Scanned, Truncated: page.Truncated,
			Live: rows, Agents: NewestPerSource(page.Events),
		}
		encoder := json.NewEncoder(stdout)
		encoder.SetIndent("", "  ")
		if err := encoder.Encode(report); err != nil {
			fmt.Fprintf(stderr, "os xs live: %v\n", err)
			return 2
		}
	} else if err := renderLive(stdout, rows, time.Now(), *format); err != nil {
		fmt.Fprintf(stderr, "os xs live: %v\n", err)
		return 2
	}
	open := 0
	for _, row := range rows {
		if !row.Stale {
			open++
		}
	}
	if !*quiet && *format != FormatJSON {
		fmt.Fprintf(stderr, "xs: %d live, %d stale\n", open, len(rows)-open)
	}
	if open > 0 {
		return 1
	}
	return 0
}

// --- show --------------------------------------------------------------------

func runShow(args []string, stdout, stderr io.Writer) int {
	// `show <subject> --limit 4` is the shape people type, but flag.Parse stops
	// at the first positional. Move the subject to the end and parse the rest.
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		args = append(append([]string{}, args[1:]...), args[0])
	}
	fs := flag.NewFlagSet("xs show", flag.ContinueOnError)
	fs.SetOutput(stderr)
	limit := fs.Int("limit", 200, "rows (1-200)")
	format := fs.String("format", FormatTOON, "toon, text or json")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	subject := fs.Arg(0)
	if subject == "" || fs.Arg(1) != "" {
		fmt.Fprintln(stderr, "os xs show: exactly one subject is required")
		return 2
	}
	if !validFormat(*format) {
		fmt.Fprintf(stderr, "os xs show: format must be toon, text or json\n")
		return 2
	}
	client, code := readClient(stderr)
	if client == nil {
		return code
	}
	page, err := client.Events(context.Background(), Query{Subject: subject, Limit: *limit})
	if err != nil {
		fmt.Fprintf(stderr, "os xs show: %v\n", err)
		return 2
	}
	if err := renderTurns(stdout, page, *format); err != nil {
		fmt.Fprintf(stderr, "os xs show: %v\n", err)
		return 2
	}
	return 0
}

// --- post --------------------------------------------------------------------

func runPost(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("xs post", flag.ContinueOnError)
	fs.SetOutput(stderr)
	subject := fs.String("subject", "", "required: <repo>:<task-id>")
	action := fs.String("action", "", "required: one line, <=500 characters")
	outcome := fs.String("outcome", "done", "done | in_progress | blocked: why | failed: why")
	rationale := fs.String("rationale", "", "diagnosis and the exact next step, <=1000")
	source := fs.String("source", "", "agent name (default $AGENT_SOURCE, else $USER)")
	files := fs.String("files", "", "comma/newline separated")
	commits := fs.String("commits", "", "comma/newline separated")
	claims := fs.String("claims", "", "comma/newline separated areas")
	baseCommit := fs.String("base-commit", "", "defaults to git HEAD when in a checkout")
	branch := fs.String("branch", "", "defaults to the current git branch")
	id := fs.String("id", "", "client UUID (default fresh; pass the old one to retry)")
	ts := fs.String("ts", "", "RFC 3339 (default now)")
	dryRun := fs.Bool("dry-run", false, "print the body and store nothing")
	quiet := fs.Bool("quiet", false, "no success line")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() > 0 {
		fmt.Fprintf(stderr, "os xs post: unexpected argument %q\n", fs.Arg(0))
		return 2
	}

	sourceName := strings.TrimSpace(*source)
	if sourceName == "" {
		sourceName = strings.TrimSpace(os.Getenv("AGENT_SOURCE"))
	}
	if sourceName == "" {
		sourceName = strings.TrimSpace(os.Getenv("USER"))
		if !*quiet {
			fmt.Fprintf(stderr, "os xs post: source defaults to %s — an agent should pass --source\n", sourceName)
		}
	}
	turn := Turn{
		ID:           *id,
		TS:           *ts,
		Source:       sourceName,
		Kind:         "turn",
		Subject:      strings.TrimSpace(*subject),
		Action:       strings.TrimSpace(*action),
		Outcome:      strings.TrimSpace(*outcome),
		Rationale:    optional(*rationale),
		FilesChanged: splitList(*files),
		Commits:      splitList(*commits),
		Claims:       splitList(*claims),
		BaseCommit:   optional(*baseCommit),
		Branch:       optional(*branch),
	}
	if turn.ID == "" {
		turn.ID = newUUID()
	}
	if turn.TS == "" {
		turn.TS = time.Now().UTC().Format(time.RFC3339)
	}
	// The id and the timestamp are normalized once, at the edge, because both have
	// a canonical spelling every reader assumes:
	//   * the client UUID is the shim's dedup key, so ABC… and abc… are two rows
	//     for one entry unless one form is chosen here;
	//   * the ledger's freshness and ordering rules compare ts lexicographically
	//     (xs-turn-query.jq: ".ts[0:19] >= cutoff"), which is only true in UTC —
	//     a +02:00 body reads two hours into the future, and with --stale-min 45
	//     that is the difference between stale and live.
	// A value that does not parse is left alone for validateTurn to reject.
	turn.ID = strings.ToLower(turn.ID)
	if at, err := time.Parse(time.RFC3339, turn.TS); err == nil {
		turn.TS = at.UTC().Format(time.RFC3339)
	}
	if turn.BaseCommit == nil && turn.Branch == nil {
		turn.BaseCommit, turn.Branch = gitContext()
	}
	if err := validateTurn(turn); err != nil {
		fmt.Fprintf(stderr, "os xs post: %v\n", err)
		return 2
	}

	body, err := json.MarshalIndent(turn, "", "  ")
	if err != nil {
		fmt.Fprintf(stderr, "os xs post: %v\n", err)
		return 2
	}
	if *dryRun {
		fmt.Fprintln(stdout, string(body))
		return 0
	}

	ctx := context.Background()
	queue := DefaultQueue()

	client, code := readClient(stderr)
	if client == nil {
		// No bearer on this host. The work is still real, and a box that holds
		// no fleet secret (vera is the designed case) is where a turn would
		// otherwise vanish: keep the body on disk so the next post holding a
		// token replays it, and keep the exit code truthful — nothing was
		// stored. Order is preserved because an append never jumps the queue.
		if queueErr := queue.Append(turn); queueErr != nil {
			fmt.Fprintf(stderr, "os xs post: queueing also failed: %v\n", queueErr)
			return code
		}
		depth, _ := queue.Depth()
		fmt.Fprintf(stderr, "os xs post: body queued at %s (depth %d) — a run with a token replays it\n", queue.Path(), depth)
		// 3, not readClient's 2: post's contract numbers the missing bearer
		// separately from bad input, and a caller retries this one with a token
		// rather than fixing its turn.
		return 3
	}

	if depth, _ := queue.Depth(); depth > 0 {
		result, replayErr := queue.Replay(ctx, client)
		if replayErr != nil {
			// Order is the ledger's only guarantee: keep this body behind the
			// queue instead of posting it out of order. An append that fails here
			// must say so — the old code discarded the error and printed "body
			// queued", which is how a lock timeout turned into a lost turn.
			if queueErr := queue.Append(turn); queueErr != nil {
				fmt.Fprintf(stderr, "os xs post: queue replay stopped (%v); keeping this body also failed: %v\n", replayErr, queueErr)
				return 4
			}
			queued, _ := queue.Depth()
			fmt.Fprintf(stderr, "os xs post: queue replay stopped (%v); body queued, depth %d\n", replayErr, queued)
			return 4
		}
		for _, rejected := range result.Rejected {
			fmt.Fprintf(stderr, "os xs post: queued entry rejected, moved aside: %s %s\n", rejected.Subject, rejected.Outcome)
		}
		if result.Stored > 0 && !*quiet {
			fmt.Fprintf(stderr, "os xs post: replayed %d queued turn(s)\n", result.Stored)
		}
	}

	result, err := client.Post(ctx, turn)
	if err != nil {
		var api *APIError
		if errors.As(err, &api) {
			fmt.Fprintf(stderr, "os xs post: %v\n", err)
			return 5
		}
		if AsUnreachable(err) {
			if queueErr := queue.Append(turn); queueErr != nil {
				fmt.Fprintf(stderr, "os xs post: %v; queueing also failed: %v\n", err, queueErr)
				return 4
			}
			depth, _ := queue.Depth()
			fmt.Fprintf(stderr, "os xs post: %v; body queued at %s (depth %d)\n", err, queue.LastPath(), depth)
			return 4
		}
		fmt.Fprintf(stderr, "os xs post: %v\n", err)
		return 2
	}

	if !*quiet {
		state := "stored"
		if result.Duplicate {
			state = "already stored"
		}
		fmt.Fprintf(stdout, "xs post: %s %s (%s, %s)\n", state, result.ID, turn.Subject, turn.Outcome)
	}
	return 0
}

func optional(value string) *string {
	trimmed := strings.TrimSpace(value)
	if trimmed == "" {
		return nil
	}
	return &trimmed
}

func newUUID() string {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		// crypto/rand failing is not a case to paper over with a guessable id.
		panic("crypto/rand: " + err.Error())
	}
	raw[6] = (raw[6] & 0x0f) | 0x40
	raw[8] = (raw[8] & 0x3f) | 0x80
	encoded := hex.EncodeToString(raw[:])
	return encoded[0:8] + "-" + encoded[8:12] + "-" + encoded[12:16] + "-" + encoded[16:20] + "-" + encoded[20:32]
}

// --- queue -------------------------------------------------------------------

func runQueue(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("xs queue", flag.ContinueOnError)
	fs.SetOutput(stderr)
	replay := fs.Bool("replay", false, "drain the queue now")
	asJSON := fs.Bool("json", false, "print depth and oldest entry as JSON")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	queue := DefaultQueue()
	turns, err := queue.Load()
	if err != nil {
		fmt.Fprintf(stderr, "os xs queue: %v\n", err)
		return 2
	}
	if *replay {
		if len(turns) == 0 {
			if !*asJSON {
				fmt.Fprintln(stdout, "xs queue: empty")
			}
			return 0
		}
		client, code := readClient(stderr)
		if client == nil {
			return code
		}
		result, replayErr := queue.Replay(context.Background(), client)
		for _, rejected := range result.Rejected {
			fmt.Fprintf(stderr, "os xs queue: rejected and moved aside: %s %s\n", rejected.Subject, rejected.Outcome)
		}
		if !*asJSON {
			fmt.Fprintf(stdout, "xs queue: replayed %d, rejected %d, remaining %d\n",
				result.Stored, len(result.Rejected), len(result.Remaining))
		}
		if replayErr != nil {
			fmt.Fprintf(stderr, "os xs queue: %v\n", replayErr)
			return 4
		}
		return 0
	}

	rejected, err := queue.RejectedDepth()
	if err != nil {
		fmt.Fprintf(stderr, "os xs queue: %v\n", err)
		return 2
	}

	if *asJSON {
		payload := map[string]any{"depth": len(turns), "path": queue.Path(), "rejected": rejected}
		if rejected > 0 {
			payload["rejected_path"] = queue.RejectedPath()
		}
		if len(turns) > 0 {
			payload["oldest"] = turns[0]
		}
		encoder := json.NewEncoder(stdout)
		encoder.SetIndent("", "  ")
		_ = encoder.Encode(payload)
		return 0
	}
	if len(turns) == 0 {
		fmt.Fprintln(stdout, "xs queue: empty")
		if rejected > 0 {
			// Still worth saying: an empty queue with refused bodies is a hole,
			// not a clean slate.
			fmt.Fprintf(stdout, "  rejected %d at %s\n", rejected, queue.RejectedPath())
		}
		return 0
	}
	fmt.Fprintf(stdout, "xs queue: %d queued at %s\n", len(turns), queue.Path())
	if rejected > 0 {
		fmt.Fprintf(stdout, "  rejected %d at %s\n", rejected, queue.RejectedPath())
	}
	oldest := turns[0]
	fmt.Fprintf(stdout, "  oldest %s %s %s %s\n", oldest.TS, oldest.Source, oldest.Subject, oldest.Outcome)
	if last, err := os.ReadFile(queue.LastPath()); err == nil {
		var turn Turn
		if json.Unmarshal(last, &turn) == nil {
			fmt.Fprintf(stdout, "  last-body %s %s %s\n", turn.TS, turn.Subject, turn.Outcome)
		}
	}
	return 0
}

// --- health ------------------------------------------------------------------

func runHealth(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("xs health", flag.ContinueOnError)
	fs.SetOutput(stderr)
	if err := fs.Parse(args); err != nil {
		return 2
	}
	client := newClient("")
	if err := client.Health(context.Background()); err != nil {
		fmt.Fprintf(stderr, "os xs health: %v\n", err)
		return 2
	}
	fmt.Fprintf(stdout, "xs: ok at %s\n", client.BaseURL)
	return 0
}

// --- schema ------------------------------------------------------------------

var (
	uuidRe    = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	sourceRe  = regexp.MustCompile(`^[A-Za-z0-9._-]{1,64}$`)
	commitRe  = regexp.MustCompile(`^[0-9a-f]{7,40}$`)
	outcomeRe = regexp.MustCompile(`^(done|in_progress|blocked|failed)(: .+)?$`)
)

// validateTurn mirrors the shim so a typo fails here, in 2, instead of costing a
// round trip and reading like a rejected post.
func validateTurn(turn Turn) error {
	if !uuidRe.MatchString(turn.ID) {
		return errors.New("id must be a UUID")
	}
	if _, err := time.Parse(time.RFC3339, turn.TS); err != nil {
		return errors.New("ts must be an RFC 3339 timestamp with a timezone")
	}
	if turn.Kind != "turn" {
		return errors.New("kind must be turn")
	}
	if !sourceRe.MatchString(turn.Source) {
		return errors.New("source must be a short agent name (letters, digits, . _ -)")
	}
	if turn.Subject == "" {
		return errors.New("--subject is required")
	}
	if len(turn.Subject) > 200 {
		return errors.New("subject is longer than 200 characters")
	}
	if turn.Action == "" {
		return errors.New("--action is required")
	}
	if len(turn.Action) > 500 {
		return errors.New("action is longer than 500 characters")
	}
	if turn.Rationale != nil && len(*turn.Rationale) > 1000 {
		return errors.New("rationale is longer than 1000 characters")
	}
	if !outcomeRe.MatchString(turn.Outcome) {
		return errors.New("outcome must be done, in_progress, blocked or failed")
	}
	head, note, noted := strings.Cut(turn.Outcome, ":")
	if head == "blocked" || head == "failed" {
		// "blocked:   " satisfies the regex's `: .+`, but a note of spaces is no
		// note: it reads as a decision the operator can act on and carries
		// nothing to act on.
		if !noted || strings.TrimSpace(note) == "" {
			return errors.New("a blocked or failed outcome needs a one-line note after ': '")
		}
	}
	for _, commit := range turn.Commits {
		if !commitRe.MatchString(commit) {
			return fmt.Errorf("commit %q must be 7..40 lowercase hex characters", commit)
		}
	}
	for _, list := range [][]string{turn.FilesChanged, turn.Commits, turn.Claims} {
		if len(list) > 100 {
			return errors.New("a list has more than 100 entries")
		}
		for _, item := range list {
			if len(item) > 300 {
				return errors.New("a list entry is longer than 300 characters")
			}
		}
	}
	return nil
}

// gitContext fills base_commit and branch from the checkout the agent is in.
// Outside a repo both stay null: a guessed hash is worse than no hash.
func gitContext() (*string, *string) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	base := strings.TrimSpace(output(ctx, "git", "rev-parse", "--short=12", "HEAD"))
	branch := strings.TrimSpace(output(ctx, "git", "rev-parse", "--abbrev-ref", "HEAD"))
	var basePtr, branchPtr *string
	if commitRe.MatchString(base) {
		basePtr = &base
	}
	if branch != "" && branch != "HEAD" {
		branchPtr = &branch
	}
	return basePtr, branchPtr
}

func output(ctx context.Context, name string, args ...string) string {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stderr = io.Discard
	raw, err := cmd.Output()
	if err != nil {
		return ""
	}
	return string(raw)
}
