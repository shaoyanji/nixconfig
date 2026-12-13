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

// RejectedDepth counts the entries a shim refused permanently. They are a ledger
// hole, not noise: the body was real work the endpoint would not take, so the
// only way it is ever noticed is if something counts it for the operator.
func (q Queue) RejectedDepth() (int, error) {
	file, err := os.Open(q.RejectedPath())
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return 0, nil
		}
		return 0, err
	}
	defer file.Close()
	count := 0
	scanner := bufio.NewScanner(file)
	scanner.Buffer(make([]byte, 0, 64*1024), 64*1024)
	for scanner.Scan() {
		if strings.TrimSpace(scanner.Text()) != "" {
			count++
		}
	}
	return count, scanner.Err()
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

	// The snapshot is the only part that needs the lock: read the queue, then
	// release it before the network. Holding it across client.Post meant a drain
	// of N entries against a slow endpoint held the queue for N×timeout, and a
	// writer that arrived meanwhile gave up after withLock's deadline and lost the
	// body it was trying to keep. Posting outside the lock is safe because the
	// client UUID is the dedup key: two drains that post the same entry store it
	// once (the shim answers 200 duplicate) and both drop it by id below.
	var snapshot []Turn
	if err := q.withLock(func() error {
		loaded, err := q.Load()
		snapshot = loaded
		return err
	}); err != nil {
		return result, err
	}
	if len(snapshot) == 0 {
		return result, nil
	}

	settled := make(map[string]bool, len(snapshot))
	var stopped error
	for _, turn := range snapshot {
		if _, err := client.Post(ctx, turn); err != nil {
			if AsUnreachable(err) {
				// Stop here so the entries after it keep their order on disk.
				stopped = err
				break
			}
			result.Rejected = append(result.Rejected, turn)
			settled[turn.ID] = true
			continue
		}
		result.Stored++
		settled[turn.ID] = true
	}

	// Drop exactly what this drain settled, by client UUID, and leave everything
	// else in place: an entry another process appended while we were posting is
	// newer than the snapshot, so it must stay behind whatever is still queued.
	if err := q.withLock(func() error {
		// Rejections are written before the queue drops them. A 4xx is a
		// permanent refusal, so the body has to exist somewhere before the only
		// other copy disappears: appending after the rewrite lost the turn
		// outright if the process died in between.
		if len(result.Rejected) > 0 {
			if err := q.appendRejected(result.Rejected); err != nil {
				return err
			}
		}
		current, err := q.Load()
		if err != nil {
			return err
		}
		remaining := make([]Turn, 0, len(current))
		for _, turn := range current {
			if settled[turn.ID] {
				continue
			}
			remaining = append(remaining, turn)
		}
		if err := q.rewrite(remaining); err != nil {
			return err
		}
		result.Remaining = remaining
		return nil
	}); err != nil {
		return result, err
	}
	if stopped != nil {
		return result, stopped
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
