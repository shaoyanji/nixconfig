# pane-watch false-IDLE markers

`pane-watch.sh` reads a *working* pane as IDLE when the busy marker is one
its regex does not know. Verified 2026-12-01: a devin pane running tool calls
reported IDLE, and an agy pane mid-command (`Running command... 1s` under
`Working...`) reported UNKNOWN, because only `working...` / `Thinking ·` /
`Running tools ·` were matched. Before pasting a fresh brief into a pane the
watcher calls IDLE, grep the capture for the full marker set — `working...`,
`thinking...`, `Working...`, `Thinking ·`, `Running tools ·`, `Running
command`, `❭ Allow` — and treat any hit as BUSY. Pasting a brief into a working
pane queues a second task; that costs more than the extra capture.
