package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func testEnv(m map[string]string) func(string) string {
	return func(k string) string { return m[k] }
}

func TestJevExclusiveRoutingSelectsTierAndStampsHeaders(t *testing.T) {
	var jevCalls int32
	jevSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&jevCalls, 1)
		if r.Header.Get("Authorization") != "Bearer apikey_test" {
			t.Errorf("expected TypeSafe bearer key, got %q", r.Header.Get("Authorization"))
		}
		var body map[string]interface{}
		_ = json.NewDecoder(r.Body).Decode(&body)
		if body["model"] != "jev-latest" {
			t.Errorf("expected model jev-latest, got %v", body["model"])
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"answers": map[string]interface{}{
				"route": map[string]interface{}{
					"choice": "fast",
					"probabilities": map[string]float64{
						"fast":    0.92,
						"coding":  0.05,
						"general": 0.03,
					},
				},
			},
		})
	}))
	defer jevSrv.Close()

	var codingHits, fastHits int32
	codingSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&codingHits, 1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"from-coding"}}]}`))
	}))
	defer codingSrv.Close()

	fastSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&fastHits, 1)
		var req map[string]interface{}
		_ = json.NewDecoder(r.Body).Decode(&req)
		if req["model"] != "nvidia/nemotron-fast" {
			t.Errorf("expected rewritten model nvidia/nemotron-fast, got %v", req["model"])
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"from-fast"}}]}`))
	}))
	defer fastSrv.Close()

	router := NewRouter(Config{
		TypeSafeEndpoint: jevSrv.URL,
		TypeSafeAPIKey:   "apikey_test",
		DecisionModel:    "jev-latest",
		MinProbability:   0.75,
		MinMargin:        0.15,
		EnvLookup: testEnv(map[string]string{
			"CODING_KEY": "k1",
			"FAST_KEY":   "k2",
		}),
	}, ChainFile{
		ExcludedOAuth: []string{"nous"},
		Lanes: []FallbackLane{
			{ID: "orcarouter", Provider: "custom", Model: "deepseek/v4.1", BaseURL: codingSrv.URL, KeyEnv: "CODING_KEY", Tier: "coding"},
			{ID: "nvidia", Provider: "nvidia", Model: "nvidia/nemotron-fast", BaseURL: fastSrv.URL, KeyEnv: "FAST_KEY", Tier: "fast"},
		},
	})

	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","messages":[{"role":"user","content":"what time is it?"}]}`))
	rec := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if got := atomic.LoadInt32(&jevCalls); got != 1 {
		t.Fatalf("expected 1 Jev call, got %d", got)
	}
	if got := atomic.LoadInt32(&fastHits); got != 1 {
		t.Fatalf("expected fast lane to be called once, got %d", got)
	}
	if got := atomic.LoadInt32(&codingHits); got != 0 {
		t.Fatalf("expected coding lane not called, got %d", got)
	}
	if rec.Header().Get("X-Jev-Routing-Engine") != "typesafe-jev" {
		t.Errorf("missing X-Jev-Routing-Engine header")
	}
	if rec.Header().Get("X-Jev-Route") != "fast" || rec.Header().Get("X-Jev-Status") != "selected" {
		t.Errorf("unexpected route headers: route=%q status=%q", rec.Header().Get("X-Jev-Route"), rec.Header().Get("X-Jev-Status"))
	}
	if rec.Header().Get("X-Upstream-Lane") != "nvidia" {
		t.Errorf("expected X-Upstream-Lane=nvidia, got %q", rec.Header().Get("X-Upstream-Lane"))
	}
}

func TestNeedsReviewFallsBackToCanonicalHermesOrderWithoutHeuristics(t *testing.T) {
	jevSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"answers": map[string]interface{}{
				"route": map[string]interface{}{
					"choice": "fast",
					"probabilities": map[string]float64{
						"fast":   0.52,
						"coding": 0.45,
					},
				},
			},
		})
	}))
	defer jevSrv.Close()

	firstSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"hermes-first"}}]}`))
	}))
	defer firstSrv.Close()

	secondSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("fast lane should not run first on needs_review")
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer secondSrv.Close()

	router := NewRouter(Config{
		TypeSafeEndpoint: jevSrv.URL,
		TypeSafeAPIKey:   "apikey_test",
		MinProbability:   0.75,
		MinMargin:        0.15,
		EnvLookup:        testEnv(map[string]string{"K1": "v1", "K2": "v2"}),
	}, ChainFile{
		Lanes: []FallbackLane{
			{ID: "orcarouter", Provider: "custom", Model: "m1", BaseURL: firstSrv.URL, KeyEnv: "K1", Tier: "coding"},
			{ID: "nvidia", Provider: "nvidia", Model: "m2", BaseURL: secondSrv.URL, KeyEnv: "K2", Tier: "fast"},
		},
	})

	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","messages":[{"role":"user","content":"hi"}]}`))
	rec := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	if rec.Header().Get("X-Jev-Status") != "needs_review" || rec.Header().Get("X-Jev-Route") != "hermes-default" {
		t.Errorf("expected needs_review/hermes-default, got %q/%q", rec.Header().Get("X-Jev-Status"), rec.Header().Get("X-Jev-Route"))
	}
	if rec.Header().Get("X-Upstream-Lane") != "orcarouter" {
		t.Errorf("expected Hermes index-0 lane orcarouter, got %q", rec.Header().Get("X-Upstream-Lane"))
	}
}

func TestHermesFallbackFailoverAndStreamRequirement(t *testing.T) {
	fail402 := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusPaymentRequired)
		_, _ = w.Write([]byte(`{"error":"free_quota_exhausted"}`))
	}))
	defer fail402.Close()

	streamOnly := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("requires_stream lane should be skipped on non-streaming request")
		w.WriteHeader(http.StatusBadRequest)
	}))
	defer streamOnly.Close()

	healthy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"call_1","type":"function","function":{"name":"shell","arguments":"{}"}}]}}]}`))
	}))
	defer healthy.Close()

	router := NewRouter(Config{
		TypeSafeAPIKey: "", // missing key -> walks canonical Hermes order
		EnvLookup:      testEnv(map[string]string{"K1": "v1", "K2": "v2", "K3": "v3"}),
	}, ChainFile{
		Lanes: []FallbackLane{
			{ID: "orcarouter", Provider: "custom", Model: "m1", BaseURL: fail402.URL, KeyEnv: "K1", Tier: "coding"},
			{ID: "openference", Provider: "custom", Model: "m2", BaseURL: streamOnly.URL, KeyEnv: "K2", Tier: "coding", RequiresStream: true},
			{ID: "runcrate", Provider: "custom", Model: "m3", BaseURL: healthy.URL, KeyEnv: "K3", Tier: "coding"},
		},
	})

	req := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","stream":false,"messages":[{"role":"user","content":"run ls"}]}`))
	rec := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 after failover, got %d: %s", rec.Code, rec.Body.String())
	}
	if rec.Header().Get("X-Upstream-Lane") != "runcrate" {
		t.Errorf("expected runcrate after failover, got %q", rec.Header().Get("X-Upstream-Lane"))
	}
	if !strings.Contains(rec.Body.String(), `"tool_calls"`) {
		t.Errorf("expected native tool_calls preserved, got %s", rec.Body.String())
	}
	if !router.isCooledDown("orcarouter") {
		t.Errorf("expected orcarouter to be placed on cooldown after 402")
	}
}

func TestStreamingSSEAndToolContinuationCache(t *testing.T) {
	var jevCalls int32
	jevSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&jevCalls, 1)
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"answers": map[string]interface{}{
				"route": map[string]interface{}{
					"choice":        "coding",
					"probabilities": map[string]float64{"coding": 0.95, "fast": 0.03, "general": 0.02},
				},
			},
		})
	}))
	defer jevSrv.Close()

	sseSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n")
	}))
	defer sseSrv.Close()

	router := NewRouter(Config{
		TypeSafeEndpoint: jevSrv.URL,
		TypeSafeAPIKey:   "apikey_test",
		EnvLookup:        testEnv(map[string]string{"K1": "v1"}),
	}, ChainFile{
		Lanes: []FallbackLane{
			{ID: "openference", Provider: "custom", Model: "m1", BaseURL: sseSrv.URL, KeyEnv: "K1", Tier: "coding", RequiresStream: true},
		},
	})

	// Turn 1: user message -> calls Jev once
	req1 := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","stream":true,"messages":[{"role":"system","content":"sys"},{"role":"user","content":"fix nix"}]}`))
	rec1 := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec1, req1)
	if rec1.Code != http.StatusOK || !strings.Contains(rec1.Body.String(), "data: [DONE]") {
		t.Fatalf("unexpected SSE response: %d %s", rec1.Code, rec1.Body.String())
	}

	// Turn 2: tool continuation -> reuses cached Jev decision without second Jev call
	req2 := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","stream":true,"messages":[{"role":"system","content":"sys"},{"role":"user","content":"fix nix"},{"role":"assistant","content":""},{"role":"tool","content":"ok"}]}`))
	rec2 := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("unexpected tool continuation status: %d", rec2.Code)
	}
	if rec2.Header().Get("X-Jev-Status") != "cached" {
		t.Errorf("expected cached Jev status on tool continuation, got %q", rec2.Header().Get("X-Jev-Status"))
	}
	if got := atomic.LoadInt32(&jevCalls); got != 1 {
		t.Errorf("expected 1 total Jev call across turn + tool continuation, got %d", got)
	}
}

func TestMeteredLanesNeverJumpFreeLanes(t *testing.T) {
	router := NewRouter(Config{
		EnvLookup: testEnv(map[string]string{"K1": "v1", "K2": "v2", "K3": "v3"}),
	}, ChainFile{
		Lanes: []FallbackLane{
			{ID: "orcarouter", Model: "m1", BaseURL: "http://127.0.0.1:1", KeyEnv: "K1", Tier: "coding"},
			{ID: "nvidia", Model: "m2", BaseURL: "http://127.0.0.1:2", KeyEnv: "K2", Tier: "fast"},
			{ID: "sailresearch", Model: "m3", BaseURL: "http://127.0.0.1:3", KeyEnv: "K3", Tier: "coding", Metered: true},
		},
	})

	ordered := router.orderCandidates("coding", "jev-auto", false)
	if len(ordered) != 3 {
		t.Fatalf("expected 3 lanes, got %d", len(ordered))
	}
	if ordered[0].ID != "orcarouter" || ordered[1].ID != "nvidia" || ordered[2].ID != "sailresearch" {
		t.Fatalf("expected free lanes before metered sailresearch, got [%s, %s, %s]",
			ordered[0].ID, ordered[1].ID, ordered[2].ID)
	}
}

func TestInconclusiveTurnDoesNotReuseStaleCachedRoute(t *testing.T) {
	var jevTurn int32
	jevSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := atomic.AddInt32(&jevTurn, 1)
		w.Header().Set("Content-Type", "application/json")
		if n == 1 {
			_ = json.NewEncoder(w).Encode(map[string]interface{}{
				"answers": map[string]interface{}{
					"route": map[string]interface{}{
						"choice":        "fast",
						"probabilities": map[string]float64{"fast": 0.92, "coding": 0.05, "general": 0.03},
					},
				},
			})
			return
		}
		// Turn 2 and its tool continuation return inconclusive needs_review
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"answers": map[string]interface{}{
				"route": map[string]interface{}{
					"choice":        "fast",
					"probabilities": map[string]float64{"fast": 0.51, "coding": 0.49},
				},
			},
		})
	}))
	defer jevSrv.Close()

	defaultSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"default"}}]}`))
	}))
	defer defaultSrv.Close()

	fastSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"role":"assistant","content":"fast"}}]}`))
	}))
	defer fastSrv.Close()

	router := NewRouter(Config{
		TypeSafeEndpoint: jevSrv.URL,
		TypeSafeAPIKey:   "apikey_test",
		EnvLookup:        testEnv(map[string]string{"K1": "v1", "K2": "v2"}),
	}, ChainFile{
		Lanes: []FallbackLane{
			{ID: "orcarouter", Model: "m1", BaseURL: defaultSrv.URL, KeyEnv: "K1", Tier: "coding"},
			{ID: "nvidia", Model: "m2", BaseURL: fastSrv.URL, KeyEnv: "K2", Tier: "fast"},
		},
	})

	// Turn 1 selects fast
	r1 := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","messages":[{"role":"system","content":"s"},{"role":"user","content":"ping"}]}`))
	rec1 := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec1, r1)
	if rec1.Header().Get("X-Upstream-Lane") != "nvidia" {
		t.Fatalf("turn 1 expected nvidia, got %q", rec1.Header().Get("X-Upstream-Lane"))
	}

	// Turn 2 gets needs_review -> hermes-default
	r2 := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","messages":[{"role":"system","content":"s"},{"role":"user","content":"ping"},{"role":"assistant","content":"pong"},{"role":"user","content":"do something ambiguous"}]}`))
	rec2 := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec2, r2)
	if rec2.Header().Get("X-Jev-Route") != "hermes-default" {
		t.Fatalf("turn 2 expected hermes-default, got %q", rec2.Header().Get("X-Jev-Route"))
	}

	// Turn 2 tool continuation must NOT reuse turn 1's cached "fast" route
	r3 := httptest.NewRequest(http.MethodPost, "/v1/chat/completions",
		strings.NewReader(`{"model":"jev-auto","messages":[{"role":"system","content":"s"},{"role":"user","content":"ping"},{"role":"assistant","content":"pong"},{"role":"user","content":"do something ambiguous"},{"role":"assistant","content":""},{"role":"tool","content":"tool output"}]}`))
	rec3 := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec3, r3)
	if rec3.Header().Get("X-Jev-Route") != "hermes-default" || rec3.Header().Get("X-Upstream-Lane") != "orcarouter" {
		t.Fatalf("turn 2 tool continuation reused stale route: route=%q lane=%q",
			rec3.Header().Get("X-Jev-Route"), rec3.Header().Get("X-Upstream-Lane"))
	}
}

func TestRouterAuthRejectsUnauthenticatedAndAllowsBearerToken(t *testing.T) {
	router := NewRouter(Config{
		AuthToken: "secret-loopback-token",
	}, ChainFile{
		Lanes: []FallbackLane{{ID: "a", Model: "m", BaseURL: "http://127.0.0.1:1"}},
	})

	// /health stays unauthenticated
	healthRec := httptest.NewRecorder()
	router.Handler().ServeHTTP(healthRec, httptest.NewRequest(http.MethodGet, "/health", nil))
	if healthRec.Code != http.StatusOK {
		t.Fatalf("expected /health 200, got %d", healthRec.Code)
	}

	// /v1/models, /v1/chat/completions, /v1/systemone reject missing/wrong bearer token
	for _, tc := range []struct {
		method string
		path   string
	}{
		{http.MethodGet, "/v1/models"},
		{http.MethodPost, "/v1/chat/completions"},
		{http.MethodPost, "/v1/systemone"},
	} {
		rec := httptest.NewRecorder()
		router.Handler().ServeHTTP(rec, httptest.NewRequest(tc.method, tc.path, strings.NewReader(`{}`)))
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("%s %s without token: expected 401, got %d", tc.method, tc.path, rec.Code)
		}

		badReq := httptest.NewRequest(tc.method, tc.path, strings.NewReader(`{}`))
		badReq.Header.Set("Authorization", "Bearer wrong-token")
		badRec := httptest.NewRecorder()
		router.Handler().ServeHTTP(badRec, badReq)
		if badRec.Code != http.StatusUnauthorized {
			t.Fatalf("%s %s with wrong token: expected 401, got %d", tc.method, tc.path, badRec.Code)
		}
	}

	// /v1/models succeeds with valid bearer token
	okReq := httptest.NewRequest(http.MethodGet, "/v1/models", nil)
	okReq.Header.Set("Authorization", "Bearer secret-loopback-token")
	okRec := httptest.NewRecorder()
	router.Handler().ServeHTTP(okRec, okReq)
	if okRec.Code != http.StatusOK {
		t.Fatalf("expected /v1/models 200 with valid token, got %d", okRec.Code)
	}
}

func TestExclusiveDecisionsEndpointFailsClosedWithoutKey(t *testing.T) {
	router := NewRouter(Config{
		TypeSafeAPIKey: "",
	}, ChainFile{
		Lanes: []FallbackLane{{ID: "a", Model: "m", BaseURL: "http://127.0.0.1:1"}},
	})

	req := httptest.NewRequest(http.MethodPost, "/v1/systemone", bytes.NewBufferString(`{"state":"hi","questions":{}}`))
	rec := httptest.NewRecorder()
	router.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusServiceUnavailable {
		body, _ := io.ReadAll(rec.Body)
		t.Fatalf("expected 503 when TYPESAFE_API_KEY missing, got %d: %s", rec.Code, string(body))
	}
}
