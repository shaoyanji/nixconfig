package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

type FallbackLane struct {
	ID             string            `json:"id"`
	Provider       string            `json:"provider"`
	Model          string            `json:"model"`
	BaseURL        string            `json:"base_url"`
	KeyEnv         string            `json:"key_env,omitempty"`
	APIKey         string            `json:"api_key,omitempty"`
	ExtraHeaders   map[string]string `json:"extra_headers,omitempty"`
	RequiresStream bool              `json:"requires_stream,omitempty"`
	Tier           string            `json:"tier,omitempty"`
	Metered        bool              `json:"metered,omitempty"`
}

type ChainFile struct {
	Source          string         `json:"source"`
	ExcludedOAuth   []string       `json:"excluded_oauth"`
	Lanes           []FallbackLane `json:"lanes"`
}

type Config struct {
	BindAddr         string
	ChainPath        string
	AuthToken        string
	TypeSafeEndpoint string
	TypeSafeAPIKey   string
	DecisionModel    string
	MinProbability   float64
	MinMargin        float64
	JevTimeout       time.Duration
	UpstreamTimeout  time.Duration
	EnvLookup        func(string) string
}

type jevDecision struct {
	Route       string
	Status      string // selected | needs_review | cached | pinned | error | missing-key
	Probability float64
	Margin      float64
}

type cachedRoute struct {
	decision  jevDecision
	expiresAt time.Time
}

type Router struct {
	cfg            Config
	lanes          []FallbackLane
	excludedOAuth  []string
	jevClient      *http.Client
	upstreamClient *http.Client

	mu        sync.Mutex
	cooldowns map[string]time.Time
	cache     map[string]cachedRoute
	now       func() time.Time
}

var routeCriteria = map[string]string{
	"fast":    "Short factual lookup, simple question, status check, greeting, quick acknowledgment, or brief conversational reply that does not require heavy coding or multi-step analysis.",
	"coding":  "Writing, debugging, refactoring, or explaining code, NixOS/Home Manager configs, shell scripts, systemd units, CI failures, git operations, or multi-step technical tool execution.",
	"general": "Long-context synthesis, summarizing documents or vault notes, writing drafts/articles, planning, open-ended research, or complex non-code reasoning.",
}

func NewRouter(cfg Config, chain ChainFile) *Router {
	if cfg.EnvLookup == nil {
		cfg.EnvLookup = os.Getenv
	}
	if cfg.JevTimeout <= 0 {
		cfg.JevTimeout = 15 * time.Second
	}
	if cfg.UpstreamTimeout <= 0 {
		cfg.UpstreamTimeout = 180 * time.Second
	}
	if cfg.DecisionModel == "" {
		cfg.DecisionModel = "jev-latest"
	}
	if cfg.MinProbability <= 0 {
		cfg.MinProbability = 0.75
	}
	if cfg.MinMargin <= 0 {
		cfg.MinMargin = 0.15
	}
	return &Router{
		cfg:           cfg,
		lanes:         chain.Lanes,
		excludedOAuth: chain.ExcludedOAuth,
		jevClient:     &http.Client{Timeout: cfg.JevTimeout},
		upstreamClient: &http.Client{
			Timeout: cfg.UpstreamTimeout,
		},
		cooldowns: make(map[string]time.Time),
		cache:     make(map[string]cachedRoute),
		now:       time.Now,
	}
}

func (r *Router) laneAPIKey(lane FallbackLane) string {
	if lane.KeyEnv != "" {
		return strings.TrimSpace(r.cfg.EnvLookup(lane.KeyEnv))
	}
	return strings.TrimSpace(lane.APIKey)
}

func (r *Router) laneConfigured(lane FallbackLane) bool {
	if lane.BaseURL == "" || lane.Model == "" {
		return false
	}
	if lane.KeyEnv != "" {
		return r.laneAPIKey(lane) != ""
	}
	return true
}

func (r *Router) isCooledDown(laneID string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	until, ok := r.cooldowns[laneID]
	if !ok {
		return false
	}
	if r.now().After(until) {
		delete(r.cooldowns, laneID)
		return false
	}
	return true
}

func (r *Router) setCooldown(laneID string, d time.Duration) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.cooldowns[laneID] = r.now().Add(d)
}

func (r *Router) cooldownCount() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	n := 0
	for id, until := range r.cooldowns {
		if now.After(until) {
			delete(r.cooldowns, id)
		} else {
			n++
		}
	}
	return n
}

func (r *Router) getCachedRoute(key string) (jevDecision, bool) {
	if key == "" {
		return jevDecision{}, false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	entry, ok := r.cache[key]
	if !ok {
		return jevDecision{}, false
	}
	if r.now().After(entry.expiresAt) {
		delete(r.cache, key)
		return jevDecision{}, false
	}
	d := entry.decision
	d.Status = "cached"
	return d, true
}

func (r *Router) deleteCachedRoute(key string) {
	if key == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.cache, key)
}

func (r *Router) putCachedRoute(key string, d jevDecision) {
	if key == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.cache) >= 128 {
		now := r.now()
		for k, v := range r.cache {
			if now.After(v.expiresAt) {
				delete(r.cache, k)
			}
		}
		if len(r.cache) >= 128 {
			r.cache = make(map[string]cachedRoute)
		}
	}
	r.cache[key] = cachedRoute{
		decision:  d,
		expiresAt: r.now().Add(15 * time.Minute),
	}
}

func extractTextContent(raw interface{}) string {
	switch v := raw.(type) {
	case string:
		return strings.TrimSpace(v)
	case []interface{}:
		var parts []string
		for _, item := range v {
			if m, ok := item.(map[string]interface{}); ok {
				if t, ok := m["text"].(string); ok && strings.TrimSpace(t) != "" {
					parts = append(parts, strings.TrimSpace(t))
				}
			}
		}
		return strings.Join(parts, "\n")
	default:
		return ""
	}
}

func conversationKey(msgs []interface{}) string {
	var firstSystem, lastUser string
	for _, item := range msgs {
		m, ok := item.(map[string]interface{})
		if !ok {
			continue
		}
		role, _ := m["role"].(string)
		if role == "system" && firstSystem == "" {
			firstSystem = extractTextContent(m["content"])
		} else if role == "user" {
			if txt := extractTextContent(m["content"]); txt != "" {
				lastUser = txt
			}
		}
	}
	if lastUser == "" {
		return ""
	}
	h := sha256.Sum256([]byte(firstSystem + "\x00" + lastUser))
	return hex.EncodeToString(h[:12])
}

func lastMessageInfo(msgs []interface{}) (lastRole string, lastUserText string) {
	for i := len(msgs) - 1; i >= 0; i-- {
		m, ok := msgs[i].(map[string]interface{})
		if !ok {
			continue
		}
		role, _ := m["role"].(string)
		if lastRole == "" {
			lastRole = role
		}
		if role == "user" && lastUserText == "" {
			lastUserText = extractTextContent(m["content"])
			break
		}
	}
	return lastRole, lastUserText
}

func truncateUTF8(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	cut := maxBytes
	for cut > 0 && (s[cut]&0xc0) == 0x80 {
		cut--
	}
	return s[:cut]
}

// classifyWithJev calls TypeSafe Jev exclusively for routing decisions.
// No heuristic keyword fallback, no OpenRouter fallback, no Laya fallback.
func (r *Router) classifyWithJev(ctx context.Context, userText string) jevDecision {
	if strings.TrimSpace(r.cfg.TypeSafeAPIKey) == "" {
		return jevDecision{Route: "hermes-default", Status: "missing-key"}
	}
	if strings.TrimSpace(userText) == "" {
		return jevDecision{Route: "hermes-default", Status: "needs_review"}
	}

	reqBody := map[string]interface{}{
		"model": r.cfg.DecisionModel,
		"state": truncateUTF8(userText, 2400),
		"questions": map[string]interface{}{
			"route": map[string]interface{}{
				"type":         "choice",
				"instructions": "Pick the single routing tier that best matches this user request.",
				"criteria":     routeCriteria,
			},
		},
	}
	bodyBytes, err := json.Marshal(reqBody)
	if err != nil {
		return jevDecision{Route: "hermes-default", Status: "error"}
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, r.cfg.TypeSafeEndpoint, bytes.NewReader(bodyBytes))
	if err != nil {
		return jevDecision{Route: "hermes-default", Status: "error"}
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+r.cfg.TypeSafeAPIKey)

	resp, err := r.jevClient.Do(req)
	if err != nil {
		log.Printf("[JEV-ROUTE-WARN] TypeSafe Jev transport error: %v", err)
		return jevDecision{Route: "hermes-default", Status: "error"}
	}
	defer resp.Body.Close()

	respBytes, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil || resp.StatusCode != http.StatusOK {
		log.Printf("[JEV-ROUTE-WARN] TypeSafe Jev returned status %d: %s", resp.StatusCode, truncateUTF8(string(respBytes), 200))
		return jevDecision{Route: "hermes-default", Status: "error"}
	}

	var parsed struct {
		Answers map[string]struct {
			Choice        string             `json:"choice"`
			Probabilities map[string]float64 `json:"probabilities"`
		} `json:"answers"`
	}
	if err := json.Unmarshal(respBytes, &parsed); err != nil {
		log.Printf("[JEV-ROUTE-WARN] malformed TypeSafe Jev JSON: %v", err)
		return jevDecision{Route: "hermes-default", Status: "error"}
	}

	ans, ok := parsed.Answers["route"]
	if !ok || ans.Choice == "" {
		return jevDecision{Route: "hermes-default", Status: "error"}
	}
	if _, valid := routeCriteria[ans.Choice]; !valid {
		return jevDecision{Route: "hermes-default", Status: "error"}
	}

	probs := make([]float64, 0, len(ans.Probabilities))
	for _, p := range ans.Probabilities {
		probs = append(probs, p)
	}
	sort.Slice(probs, func(i, j int) bool { return probs[i] > probs[j] })

	topProb := ans.Probabilities[ans.Choice]
	if topProb == 0 && len(probs) > 0 {
		topProb = probs[0]
	}
	secondProb := 0.0
	if len(probs) > 1 {
		secondProb = probs[1]
	}
	margin := topProb - secondProb
	if margin < 0 {
		margin = 0
	}

	if topProb >= r.cfg.MinProbability && margin >= r.cfg.MinMargin {
		return jevDecision{
			Route:       ans.Choice,
			Status:      "selected",
			Probability: topProb,
			Margin:      margin,
		}
	}

	return jevDecision{
		Route:       "hermes-default",
		Status:      "needs_review",
		Probability: topProb,
		Margin:      margin,
	}
}

func (r *Router) orderCandidates(route, requestedModel string, wantStream bool) []FallbackLane {
	var primary, rest, metered, cooled []FallbackLane

	pinnedLane := strings.TrimPrefix(requestedModel, "lane:")
	isPinned := strings.HasPrefix(requestedModel, "lane:") && pinnedLane != ""

	for _, lane := range r.lanes {
		if !r.laneConfigured(lane) {
			continue
		}
		if lane.RequiresStream && !wantStream {
			continue
		}
		if r.isCooledDown(lane.ID) {
			cooled = append(cooled, lane)
			continue
		}
		if isPinned {
			if lane.ID == pinnedLane {
				primary = append(primary, lane)
			} else if lane.Metered {
				metered = append(metered, lane)
			} else {
				rest = append(rest, lane)
			}
			continue
		}
		if lane.Metered {
			metered = append(metered, lane)
			continue
		}
		if route != "" && route != "hermes-default" && lane.Tier == route {
			primary = append(primary, lane)
		} else {
			rest = append(rest, lane)
		}
	}

	ordered := make([]FallbackLane, 0, len(primary)+len(rest)+len(metered)+len(cooled))
	ordered = append(ordered, primary...)
	ordered = append(ordered, rest...)
	ordered = append(ordered, metered...)
	ordered = append(ordered, cooled...)
	return ordered
}

func shouldFailoverStatus(status int, body []byte) (bool, time.Duration) {
	if status >= 500 {
		return true, 60 * time.Second
	}
	switch status {
	case http.StatusUnauthorized, http.StatusPaymentRequired, http.StatusForbidden:
		return true, 300 * time.Second
	case http.StatusRequestTimeout, http.StatusTooManyRequests:
		return true, 60 * time.Second
	case http.StatusBadRequest:
		lower := strings.ToLower(string(body))
		if strings.Contains(lower, "streaming_required") || strings.Contains(lower, "stream") && strings.Contains(lower, "required") {
			return true, 15 * time.Second
		}
	}
	return false, 0
}

func writeJSONError(w http.ResponseWriter, status int, code, message string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]interface{}{
		"error": map[string]interface{}{
			"message": message,
			"type":    code,
			"code":    code,
		},
	})
}

func (r *Router) stampJevHeaders(w http.ResponseWriter, d jevDecision, lane FallbackLane) {
	w.Header().Set("X-Jev-Routing-Engine", "typesafe-jev")
	w.Header().Set("X-Jev-Route", d.Route)
	w.Header().Set("X-Jev-Status", d.Status)
	if d.Probability > 0 {
		w.Header().Set("X-Jev-Probability", fmt.Sprintf("%.4f", d.Probability))
		w.Header().Set("X-Jev-Margin", fmt.Sprintf("%.4f", d.Margin))
	}
	if lane.ID != "" {
		w.Header().Set("X-Upstream-Lane", lane.ID)
		w.Header().Set("X-Upstream-Model", lane.Model)
	}
}

func (r *Router) handleChatCompletions(w http.ResponseWriter, req *http.Request) {
	if req.Method != http.MethodPost {
		writeJSONError(w, http.StatusMethodNotAllowed, "method_not_allowed", "POST required")
		return
	}

	rawBody, err := io.ReadAll(io.LimitReader(req.Body, 16<<20))
	if err != nil {
		writeJSONError(w, http.StatusBadRequest, "read_error", "failed to read request body")
		return
	}

	var payload map[string]interface{}
	if err := json.Unmarshal(rawBody, &payload); err != nil {
		writeJSONError(w, http.StatusBadRequest, "invalid_json", "invalid JSON request body")
		return
	}

	requestedModel, _ := payload["model"].(string)
	wantStream, _ := payload["stream"].(bool)
	msgs, _ := payload["messages"].([]interface{})

	var decision jevDecision
	if strings.HasPrefix(requestedModel, "lane:") {
		decision = jevDecision{
			Route:  strings.TrimPrefix(requestedModel, "lane:"),
			Status: "pinned",
		}
	} else {
		lastRole, lastUser := lastMessageInfo(msgs)
		convKey := conversationKey(msgs)
		if lastRole == "tool" {
			if cached, ok := r.getCachedRoute(convKey); ok {
				decision = cached
			} else {
				decision = r.classifyWithJev(req.Context(), lastUser)
				if decision.Status == "selected" {
					r.putCachedRoute(convKey, decision)
				}
			}
		} else {
			decision = r.classifyWithJev(req.Context(), lastUser)
			if decision.Status == "selected" {
				r.putCachedRoute(convKey, decision)
			} else {
				r.deleteCachedRoute(convKey)
			}
		}
	}

	candidates := r.orderCandidates(decision.Route, requestedModel, wantStream)
	if len(candidates) == 0 {
		writeJSONError(w, http.StatusServiceUnavailable, "no_configured_lanes",
			"no Hermes fallback lanes are configured with credentials for this request")
		return
	}

	var lastStatus int
	var lastBody []byte
	var lastErr error

	for _, lane := range candidates {
		payload["model"] = lane.Model
		forwardBytes, err := json.Marshal(payload)
		if err != nil {
			writeJSONError(w, http.StatusInternalServerError, "marshal_error", "failed to serialize upstream payload")
			return
		}

		endpoint := strings.TrimRight(lane.BaseURL, "/") + "/chat/completions"
		upReq, err := http.NewRequestWithContext(req.Context(), http.MethodPost, endpoint, bytes.NewReader(forwardBytes))
		if err != nil {
			lastErr = err
			continue
		}
		upReq.Header.Set("Content-Type", "application/json")
		if apiKey := r.laneAPIKey(lane); apiKey != "" {
			upReq.Header.Set("Authorization", "Bearer "+apiKey)
		}
		for k, v := range lane.ExtraHeaders {
			upReq.Header.Set(k, v)
		}

		start := time.Now()
		resp, err := r.upstreamClient.Do(upReq)
		if err != nil {
			if req.Context().Err() != nil {
				return
			}
			r.setCooldown(lane.ID, 60*time.Second)
			lastErr = err
			log.Printf("[FALLBACK] lane=%s model=%s transport error: %v", lane.ID, lane.Model, err)
			continue
		}

		if resp.StatusCode == http.StatusOK {
			log.Printf("[SERVED] route=%s(%s p=%.2f m=%.2f) lane=%s model=%s stream=%v ttfb=%v",
				decision.Route, decision.Status, decision.Probability, decision.Margin,
				lane.ID, lane.Model, wantStream, time.Since(start).Round(time.Millisecond))

			r.stampJevHeaders(w, decision, lane)
			if ct := resp.Header.Get("Content-Type"); ct != "" {
				w.Header().Set("Content-Type", ct)
			} else if wantStream {
				w.Header().Set("Content-Type", "text/event-stream")
			} else {
				w.Header().Set("Content-Type", "application/json")
			}
			if wantStream {
				w.Header().Set("Cache-Control", "no-cache")
				w.Header().Set("Connection", "keep-alive")
			}
			w.WriteHeader(http.StatusOK)

			if flusher, ok := w.(http.Flusher); ok && wantStream {
				buf := make([]byte, 4096)
				for {
					n, readErr := resp.Body.Read(buf)
					if n > 0 {
						_, _ = w.Write(buf[:n])
						flusher.Flush()
					}
					if readErr != nil {
						break
					}
				}
			} else {
				_, _ = io.Copy(w, resp.Body)
			}
			resp.Body.Close()
			return
		}

		errBody, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
		resp.Body.Close()

		if failover, cd := shouldFailoverStatus(resp.StatusCode, errBody); failover {
			r.setCooldown(lane.ID, cd)
			lastStatus = resp.StatusCode
			lastBody = errBody
			log.Printf("[FALLBACK] lane=%s model=%s status=%d cooldown=%v body=%s",
				lane.ID, lane.Model, resp.StatusCode, cd, truncateUTF8(string(errBody), 160))
			continue
		}

		// Request-side 4xx (not a provider failure): return verbatim rather than masking a bad request.
		r.stampJevHeaders(w, decision, lane)
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(resp.StatusCode)
		_, _ = w.Write(errBody)
		return
	}

	if lastStatus != 0 {
		writeJSONError(w, http.StatusBadGateway, "all_fallbacks_failed",
			fmt.Sprintf("all %d Hermes fallback lanes failed (last status %d: %s)",
				len(candidates), lastStatus, truncateUTF8(string(lastBody), 160)))
		return
	}
	writeJSONError(w, http.StatusBadGateway, "all_fallbacks_failed",
		fmt.Sprintf("all %d Hermes fallback lanes failed: %v", len(candidates), lastErr))
}

// handleDecisions proxies directly and exclusively to TypeSafe Jev (no Laya or OpenRouter fallback).
func (r *Router) handleDecisions(w http.ResponseWriter, req *http.Request) {
	if req.Method != http.MethodPost {
		writeJSONError(w, http.StatusMethodNotAllowed, "method_not_allowed", "POST required")
		return
	}
	if strings.TrimSpace(r.cfg.TypeSafeAPIKey) == "" {
		writeJSONError(w, http.StatusServiceUnavailable, "typesafe_key_missing",
			"TYPESAFE_API_KEY is not configured; refusing non-TypeSafe decision fallback")
		return
	}
	rawBody, err := io.ReadAll(io.LimitReader(req.Body, 4<<20))
	if err != nil {
		writeJSONError(w, http.StatusBadRequest, "read_error", "failed to read request body")
		return
	}
	var payload map[string]interface{}
	if err := json.Unmarshal(rawBody, &payload); err != nil {
		writeJSONError(w, http.StatusBadRequest, "invalid_json", "invalid JSON payload")
		return
	}
	if m, ok := payload["model"].(string); !ok || m == "" || strings.HasPrefix(m, "policy:") {
		payload["model"] = r.cfg.DecisionModel
	}
	forwardBytes, err := json.Marshal(payload)
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, "marshal_error", "failed to serialize payload")
		return
	}

	upReq, err := http.NewRequestWithContext(req.Context(), http.MethodPost, r.cfg.TypeSafeEndpoint, bytes.NewReader(forwardBytes))
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, "request_error", err.Error())
		return
	}
	upReq.Header.Set("Content-Type", "application/json")
	upReq.Header.Set("Authorization", "Bearer "+r.cfg.TypeSafeAPIKey)

	resp, err := r.jevClient.Do(upReq)
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, "typesafe_unreachable",
			fmt.Sprintf("TypeSafe Jev unreachable (exclusive mode, no fallback): %v", err))
		return
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, "typesafe_read_error", "failed to read TypeSafe response")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("X-Decision-Provider", "typesafe")
	w.WriteHeader(resp.StatusCode)
	_, _ = w.Write(respBody)
}

func (r *Router) handleModels(w http.ResponseWriter, req *http.Request) {
	data := []map[string]interface{}{
		{
			"id":       "jev-auto",
			"object":   "model",
			"owned_by": "zeroclaw-jev-router",
		},
	}
	for _, lane := range r.lanes {
		if !r.laneConfigured(lane) {
			continue
		}
		data = append(data, map[string]interface{}{
			"id":       "lane:" + lane.ID,
			"object":   "model",
			"owned_by": lane.Provider,
		})
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]interface{}{
		"object": "list",
		"data":   data,
	})
}

func (r *Router) handleHealth(w http.ResponseWriter, req *http.Request) {
	configured := 0
	laneIDs := make([]string, 0, len(r.lanes))
	for _, lane := range r.lanes {
		if r.laneConfigured(lane) {
			configured++
			laneIDs = append(laneIDs, lane.ID)
		}
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]interface{}{
		"status":               "ok",
		"router":               "zeroclaw-jev-router",
		"routing_engine":       "typesafe-jev-exclusive",
		"typesafe_endpoint":    r.cfg.TypeSafeEndpoint,
		"decision_model":       r.cfg.DecisionModel,
		"typesafe_key_present": strings.TrimSpace(r.cfg.TypeSafeAPIKey) != "",
		"chain_count":          len(r.lanes),
		"configured_lanes":     configured,
		"cooled_down_lanes":    r.cooldownCount(),
		"excluded_oauth":       r.excludedOAuth,
		"lanes":                laneIDs,
	})
}

func (r *Router) requireAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, req *http.Request) {
		expected := strings.TrimSpace(r.cfg.AuthToken)
		if expected != "" {
			got := strings.TrimSpace(strings.TrimPrefix(req.Header.Get("Authorization"), "Bearer "))
			if !strings.HasPrefix(req.Header.Get("Authorization"), "Bearer ") ||
				subtle.ConstantTimeCompare([]byte(got), []byte(expected)) != 1 {
				writeJSONError(w, http.StatusUnauthorized, "unauthorized", "valid bearer token required")
				return
			}
		}
		next(w, req)
	}
}

func (r *Router) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/health", r.handleHealth)
	mux.HandleFunc("/v1/models", r.requireAuth(r.handleModels))
	mux.HandleFunc("/v1/chat/completions", r.requireAuth(r.handleChatCompletions))
	mux.HandleFunc("/v1/decisions", r.requireAuth(r.handleDecisions))
	mux.HandleFunc("/v1/systemone", r.requireAuth(r.handleDecisions))
	return mux
}

func getEnv(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func getEnvFloat(key string, fallback float64) float64 {
	v := strings.TrimSpace(os.Getenv(key))
	if v == "" {
		return fallback
	}
	f, err := strconv.ParseFloat(v, 64)
	if err != nil {
		return fallback
	}
	return f
}

func loadChainFile(path string) (ChainFile, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return ChainFile{}, err
	}
	var cf ChainFile
	if err := json.Unmarshal(raw, &cf); err != nil {
		return ChainFile{}, err
	}
	if len(cf.Lanes) == 0 {
		return ChainFile{}, fmt.Errorf("chain file %s has no fallback lanes", path)
	}
	return cf, nil
}

func main() {
	bind := getEnv("BIND", "127.0.0.1")
	port := getEnv("PORT", "42618")
	chainPath := getEnv("HERMES_FALLBACK_CHAIN", "")
	if chainPath == "" {
		log.Fatal("HERMES_FALLBACK_CHAIN must point to the compiled Hermes fallback JSON")
	}
	chain, err := loadChainFile(chainPath)
	if err != nil {
		log.Fatalf("failed to load Hermes fallback chain %s: %v", chainPath, err)
	}

	cfg := Config{
		BindAddr:         bind + ":" + port,
		ChainPath:        chainPath,
		AuthToken:        os.Getenv("ROUTER_AUTH_TOKEN"),
		TypeSafeEndpoint: getEnv("TYPESAFE_ENDPOINT", "https://api.typesafe.ai/v1/systemone"),
		TypeSafeAPIKey:   os.Getenv("TYPESAFE_API_KEY"),
		DecisionModel:    getEnv("DEFAULT_DECISION_MODEL", "jev-latest"),
		MinProbability:   getEnvFloat("JEV_MIN_PROBABILITY", 0.75),
		MinMargin:        getEnvFloat("JEV_MIN_MARGIN", 0.15),
	}

	router := NewRouter(cfg, chain)
	server := &http.Server{
		Addr:              cfg.BindAddr,
		Handler:           router.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM)

	go func() {
		log.Printf("zeroclaw-jev-router listening on %s (lanes=%d, typesafe=%s, key=%v)",
			cfg.BindAddr, len(chain.Lanes), cfg.TypeSafeEndpoint, strings.TrimSpace(cfg.TypeSafeAPIKey) != "")
		if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("server listen failed: %v", err)
		}
	}()

	<-stop
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = server.Shutdown(ctx)
}
