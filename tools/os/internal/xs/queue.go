package xs

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// Queue is the durable half of the protocol: an entry that cannot reach the shim
// is kept on disk and replayed by the next post that does. Replay is idempotent
// because the client UUID is the dedup key.
type Queue struct {
	Dir string
}

// DefaultQueue honours XDG_STATE_HOME, then ~/.local/state.
func DefaultQueue() Queue {
	base := strings.TrimSpace(os.Getenv("XDG_STATE_HOME"))
	if base == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			home = "."
		}
		base = filepath.Join(home, ".local", "state")
	}
	return Queue{Dir: filepath.Join(base, "agent-turns")}
}

func (q Queue) Path() string         { return filepath.Join(q.Dir, "queue.jsonl") }
func (q Queue) RejectedPath() string { return filepath.Join(q.Dir, "queue.rejected.jsonl") }
func (q Queue) LastPath() string     { return filepath.Join(q.Dir, "last-turn.json") }
func (q Queue) lockPath() string     { return filepath.Join(q.Dir, ".post.lock") }

func (q Queue) withLock(fn func() error) error {
	if err := os.MkdirAll(q.Dir, 0o700); err != nil {
		return err
	}
	file, err := os.OpenFile(q.lockPath(), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer file.Close()

	deadline := time.Now().Add(30 * time.Second)
	for {
		err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			break
		}
		if err != syscall.EWOULDBLOCK {
			return fmt.Errorf("lock %s: %w", q.lockPath(), err)
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("another post holds %s", q.lockPath())
		}
		time.Sleep(10 * time.Millisecond)
	}
	defer func() { _ = syscall.Flock(int(file.Fd()), syscall.LOCK_UN) }()
	return fn()
}

// Depth is the number of queued entries.
func (q Queue) Depth() (int, error) {
	entries, err := q.Load()
	return len(entries), err
}

// Load reads the queue oldest first. A malformed line is reported as an error
// rather than silently dropped; Queue.Replay moves it to the rejected file.
func (q Queue) Load() ([]Turn, error) {
	file, err := os.Open(q.Path())
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	defer file.Close()

	var turns []Turn
	scanner := bufio.NewScanner(file)
	scanner.Buffer(make([]byte, 0, 64*1024), 64*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var turn Turn
		if err := json.Unmarshal([]byte(line), &turn); err != nil {
			return nil, fmt.Errorf("queue entry is not a turn: %w", err)
		}
		turns = append(turns, turn)
	}
	return turns, scanner.Err()
}

// Append stores one body and is also the last-body breadcrumb an operator reads
// when a post fails. Mode 0600: a rationale stays private state.
func (q Queue) Append(turn Turn) error {
	return q.withLock(func() error {
		return q.appendUnlocked(turn)
	})
}

func (q Queue) appendUnlocked(turn Turn) error {
	line, err := json.Marshal(turn)
	if err != nil {
		return err
	}
	file, err := os.OpenFile(q.Path(), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	if _, err := file.Write(append(line, '\n')); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return writeLast(q, turn)
}

func writeLast(q Queue, turn Turn) error {
	body, err := json.MarshalIndent(turn, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(q.Dir, 0o700); err != nil {
		return err
	}
	return os.WriteFile(q.LastPath(), append(body, '\n'), 0o600)
}

// ReplayResult is what one drain did. Stored includes duplicates (a body the
// shim already holds), Rejected are the 4xx bodies that will never be accepted,
// and Remaining is what is still on disk after a transport failure.
type ReplayResult struct {
	Stored    int
	Rejected  []Turn
	Remaining []Turn
}

// Replay posts queued entries oldest first. It stops at the first transport
// failure, leaving that entry and everything after it in place, because order is
// the only thing that makes the ledger readable.
func (q Queue) Replay(ctx context.Context, client *Client) (ReplayResult, error) {
	var result ReplayResult
	err := q.withLock(func() error {
		var replayErr error
		result, replayErr = q.replayUnlocked(ctx, client)
		return replayErr
	})
	return result, err
}

func (q Queue) replayUnlocked(ctx context.Context, client *Client) (ReplayResult, error) {
	var result ReplayResult
	turns, err := q.Load()
	if err != nil {
		return result, err
	}
	if len(turns) == 0 {
		return result, nil
	}

	for i, turn := range turns {
		if _, err := client.Post(ctx, turn); err != nil {
			if AsUnreachable(err) {
				result.Remaining = turns[i:]
				if rwErr := q.rewrite(result.Remaining); rwErr != nil {
					return result, rwErr
				}
				return result, err
			}
			result.Rejected = append(result.Rejected, turn)
			continue
		}
		result.Stored++
	}

	if err := q.rewrite(nil); err != nil {
		return result, err
	}
	if len(result.Rejected) > 0 {
		if err := q.appendRejected(result.Rejected); err != nil {
			return result, err
		}
	}
	return result, nil
}

func (q Queue) rewrite(turns []Turn) error {
	if len(turns) == 0 {
		err := os.Remove(q.Path())
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	if err := os.MkdirAll(q.Dir, 0o700); err != nil {
		return err
	}
	tmp := q.Path() + ".tmp"
	file, err := os.OpenFile(tmp, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	writer := bufio.NewWriter(file)
	for _, turn := range turns {
		line, err := json.Marshal(turn)
		if err != nil {
			file.Close()
			return err
		}
		if _, err := writer.Write(append(line, '\n')); err != nil {
			file.Close()
			return err
		}
	}
	if err := writer.Flush(); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, q.Path())
}

func (q Queue) appendRejected(turns []Turn) error {
	file, err := os.OpenFile(q.RejectedPath(), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	defer file.Close()
	for _, turn := range turns {
		line, err := json.Marshal(turn)
		if err != nil {
			return err
		}
		if _, err := file.Write(append(line, '\n')); err != nil {
			return err
		}
	}
	return nil
}
