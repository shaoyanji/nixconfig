# Pane inputs: named buffers, the client target, and agy's vim editor

Use `load-buffer` + `paste-buffer` for anything longer than a few words:
`send-keys` mangles long strings, and a stray earlier `Esc` can prefix `^[` or
land the text in a vim editor. On tmux >=3.6 (fleet runs 3.8) `load-buffer -t` is
target-**client**, not a pane, so use a named buffer:

```bash
tmux load-buffer -b task-<lane> '<task-file>'
tmux paste-buffer -b task-<lane> -t <target>
tmux send-keys -t <target> Enter
```

Verify the pane is not in `-- INSERT --` and the text is in the input box before
the final Enter. agy opens a vim editor on Enter: `Esc` then `:wq` submits.
