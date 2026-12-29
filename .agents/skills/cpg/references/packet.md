# cpg packet rules (follow these every time)

Use `scripts/task/cpg-packet.sh`. Do not call `cpg chat` by hand for a packet.

1. **One question, one answer.** Write one `?`, at the end of the question.
   Do not put a second question in the same packet.
2. **15,000 characters is a wall.** Put the question and the material in one
   packet under 15,000 characters. If it is too big, cut the material down.
   Never truncate silently.
3. **Material goes in the argument, never stdin.** Use `--material "text"` or
   `--material-file path`. Do not pipe, do not use `-`. The script closes stdin
   on send.
4. **Dry run is the default.** Without `--send`, the script prints the packet
   and calls nothing. Check the printed packet before you send.
5. **Say who asked and why.** Always pass `--requester` (Matt, Claude or Quill)
   and `--purpose` (short phrase).
6. **Bound the answer.** Keep `--max-lines` (default 12) and `--max-chars`
   (default 2000). The packet tells the model the bound.
7. **Log the verdict.** Read the answer, then run:
   `bash scripts/task/cpg-packet.sh verdict <packet-id> used|ignored|wrong`.
   One packet gets one verdict. No verdict is not done.

Commands:

```bash
# 1) dry run: prints the packet, sends nothing, logs nothing
bash scripts/task/cpg-packet.sh send \
  --requester Claude --purpose "name check" \
  --question "Which name is clearer for this script?" \
  --material-file /tmp/names.txt

# 2) send after you read the packet (costs ~7 queries)
bash scripts/task/cpg-packet.sh send --send \
  --requester Claude --purpose "name check" \
  --question "Which name is clearer for this script?" \
  --material-file /tmp/names.txt

# 3) log what you did with the answer
bash scripts/task/cpg-packet.sh verdict pkt-... used
```

- Exit 2: bad packet (no `?`, two `?`, over cap, stdin material).
- Exit 6: budget cannot cover one call. Stop; do not retry.
- Exit 4: verdict refused (unknown packet, or already has a verdict).
- The script records requester, purpose, model, query delta and packet id in
  `cpg-ledger.sh`. Read the day with
  `bash scripts/task/cpg-ledger.sh read`.
- Never put secrets, tokens, private mail or personal data in a packet.
