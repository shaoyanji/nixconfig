package xs

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// DefaultURL is the tailnet serve front for the shim on delphi. The bare
// 127.0.0.1:8449 is not the same service: TLS is keyed to the DNS name.
const DefaultURL = "https://delphi.cloudforest-kardashev.ts.net:8449"

// Client is one authenticated reader/writer. It never logs or prints Token.
type Client struct {
	BaseURL string
	Token   string
	HTTP    *http.Client
}

// Query is the read filter. Empty fields do not narrow; Limit 0 asks the shim
// for its default of 50.
//
// There is deliberately no Source here. The shim honours a source= parameter,
// and sending it narrows the events the liveness rule reads: a lane closed by
// another agent (xs-reap, hermes, the steward) then reads back as in_progress
// through its owner's own filter, and the owner re-issues the order each tick.
// scripts/task/xs-turn-list.sh records the same rule and the measurement behind
// it (2026-12-02, four route rows for one checkout), so --source is a display
// filter applied to the decoded turns, never a request parameter.
type Query struct {
	Repo    string
	Subject string
	Limit   int
}

// APIError is a 4xx answer: the entry was refused and nothing was stored. The
// body's error line names the field, never the value.
type APIError struct {
	Status  int
	Message string
}

func (e *APIError) Error() string {
	if e.Message == "" {
		return fmt.Sprintf("xs rejected the request (HTTP %d)", e.Status)
	}
	return fmt.Sprintf("xs rejected the request (HTTP %d): %s", e.Status, e.Message)
}

// ErrUnreachable marks a transport failure or a 5xx, the case the queue exists
// for. Callers test it with errors.As.
type ErrUnreachable struct{ Err error }

func (e *ErrUnreachable) Error() string { return "xs unavailable: " + e.Err.Error() }
func (e *ErrUnreachable) Unwrap() error { return e.Err }

func (c *Client) client() *http.Client {
	if c.HTTP != nil {
		return c.HTTP
	}
	return &http.Client{Timeout: 15 * time.Second}
}

func (c *Client) endpoint(path string, q url.Values) string {
	base := strings.TrimRight(c.BaseURL, "/")
	if base == "" {
		base = DefaultURL
	}
	if len(q) == 0 {
		return base + path
	}
	return base + path + "?" + q.Encode()
}

// Events reads one page. A filtered query scans the shim's log rather than just
// the newest page, so an old resumable subject is still found.
func (c *Client) Events(ctx context.Context, q Query) (*Page, error) {
	values := url.Values{}
	if q.Repo != "" {
		values.Set("repo", q.Repo)
	}
	if q.Subject != "" {
		values.Set("subject", q.Subject)
	}
	if q.Limit > 0 {
		values.Set("limit", strconv.Itoa(q.Limit))
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.endpoint("/v1/events", values), nil)
	if err != nil {
		return nil, err
	}
	if c.Token != "" {
		req.Header.Set("Authorization", "Bearer "+c.Token)
	}
	resp, err := c.client().Do(req)
	if err != nil {
		return nil, &ErrUnreachable{Err: err}
	}
	defer resp.Body.Close()

	switch {
	case resp.StatusCode == http.StatusOK:
	case resp.StatusCode >= 400 && resp.StatusCode < 500:
		return nil, &APIError{Status: resp.StatusCode, Message: errorLine(resp.Body)}
	default:
		return nil, &ErrUnreachable{Err: fmt.Errorf("HTTP %d: %s", resp.StatusCode, errorLine(resp.Body))}
	}

	var page Page
	dec := json.NewDecoder(resp.Body)
	if err := dec.Decode(&page); err != nil {
		return nil, &ErrUnreachable{Err: fmt.Errorf("decoding the events page: %w", err)}
	}
	return &page, nil
}

// Post appends one turn. A 200 is not a failure: the UUID was already stored, so
// a retried or replayed body is idempotent.
func (c *Client) Post(ctx context.Context, turn Turn) (*PostResult, error) {
	body, err := json.Marshal(turn)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.endpoint("/v1/events", nil), bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	if c.Token != "" {
		req.Header.Set("Authorization", "Bearer "+c.Token)
	}
	resp, err := c.client().Do(req)
	if err != nil {
		return nil, &ErrUnreachable{Err: err}
	}
	defer resp.Body.Close()

	switch {
	case resp.StatusCode == http.StatusCreated || resp.StatusCode == http.StatusOK:
	case resp.StatusCode >= 400 && resp.StatusCode < 500:
		return nil, &APIError{Status: resp.StatusCode, Message: errorLine(resp.Body)}
	default:
		return nil, &ErrUnreachable{Err: fmt.Errorf("HTTP %d: %s", resp.StatusCode, errorLine(resp.Body))}
	}

	var result PostResult
	if err := json.NewDecoder(resp.Body).Decode(&result); err != nil {
		return nil, &ErrUnreachable{Err: fmt.Errorf("decoding the append answer: %w", err)}
	}
	return &result, nil
}

// Health answers without a token; a transport error here is a real fault, not
// an auth one.
func (c *Client) Health(ctx context.Context) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.endpoint("/healthz", nil), nil)
	if err != nil {
		return err
	}
	resp, err := c.client().Do(req)
	if err != nil {
		return &ErrUnreachable{Err: err}
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return &ErrUnreachable{Err: fmt.Errorf("healthz answered HTTP %d", resp.StatusCode)}
	}
	return nil
}

// errorLine extracts the shim's {"error": "..."} body without echoing a value.
func errorLine(r io.Reader) string {
	raw, err := io.ReadAll(io.LimitReader(r, 4096))
	if err != nil {
		return ""
	}
	var payload struct {
		Error string `json:"error"`
	}
	if json.Unmarshal(raw, &payload) == nil && payload.Error != "" {
		return payload.Error
	}
	return strings.TrimSpace(string(raw))
}

// AsUnreachable reports whether err is a transport fault worth queueing.
func AsUnreachable(err error) bool {
	var target *ErrUnreachable
	return errors.As(err, &target)
}
