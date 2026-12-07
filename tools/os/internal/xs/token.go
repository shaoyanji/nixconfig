package xs

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
)

// ResolveURL reads XS_TURNS_URL, else the tailnet front.
func ResolveURL() string {
	if v := strings.TrimSpace(os.Getenv("XS_TURNS_URL")); v != "" {
		return v
	}
	return DefaultURL
}

// ResolveToken finds the bearer in the same places the shell tools do, in the
// order an agent's environment already supplies it:
//
//	AGENT_TURNS_TOKEN
//	$AGENT_TURNS_TOKEN_FILE        (sops-nix units hand the path, not the value)
//	$XDG_CONFIG_HOME/agent-turns/token
//	~/.config/agent-turns/token
//	~/.config/fleet/env            (AGENT_TURNS_TOKEN=…)
//
// A token value is returned, never logged. The fleet env file is parsed for the
// one key instead of being printed, so unrelated secrets never reach a terminal.
func ResolveToken() (string, error) {
	if v := strings.TrimSpace(os.Getenv("AGENT_TURNS_TOKEN")); v != "" {
		return v, nil
	}
	if path := strings.TrimSpace(os.Getenv("AGENT_TURNS_TOKEN_FILE")); path != "" {
		if v := readTokenFile(path); v != "" {
			return v, nil
		}
	}
	for _, path := range tokenPaths() {
		if v := readTokenFile(path); v != "" {
			return v, nil
		}
	}
	return "", errors.New("no bearer token: set AGENT_TURNS_TOKEN or write ~/.config/agent-turns/token")
}

func tokenPaths() []string {
	configHome := strings.TrimSpace(os.Getenv("XDG_CONFIG_HOME"))
	if configHome == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return nil
		}
		configHome = filepath.Join(home, ".config")
	}
	return []string{
		filepath.Join(configHome, "agent-turns", "token"),
		filepath.Join(configHome, "fleet", "env"),
	}
}

func readTokenFile(path string) string {
	raw, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	text := strings.TrimSpace(string(raw))
	if text == "" {
		return ""
	}
	// A bare token file wins only when it is one value, not a KEY=VALUE plane.
	if !strings.Contains(text, "\n") && !strings.Contains(text, "=") {
		return text
	}
	for _, line := range strings.Split(string(raw), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		if !ok || strings.TrimSpace(key) != "AGENT_TURNS_TOKEN" {
			continue
		}
		return strings.TrimSpace(value)
	}
	return ""
}
