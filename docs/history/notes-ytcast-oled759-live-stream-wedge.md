# Playing anything on the 65OLED759: UPnP renderer on 49152, YouTube by Lounge

Archived from the `AGENTS.nix` note `ytcast-oled759-live-stream-wedge` (kind reference, status DELIVERED, dated 2026-11-11), moved here on 2026-11-28 to bring the notes file under its shrink-only ceiling. The note keeps its summary and this pointer.

**The TV.** Philips 65OLED759/12 at 192.168.3.26, Titan OS: jointSPACE 1925, `_philipstv_s_rpc._tcp` 1926,
secure-mqtt 8883 — no Cast receiver, no DIAL, nothing on 8008/8009, and SSDP M-SEARCH gets zero replies,
so discovery tools conclude there is no renderer. Port **49152** is the way in.

**Any local file, via DLNA.** `curl http://192.168.3.26:49152/description.xml` returns MediaRenderer:1
(DMR-1.50) with AVTransport at `/avt_control`. Verified 2026-11-11: browse Jellyfin's ContentDirectory
(library `arr`), take the item's `res` URL, SOAP SetAVTransportURI + Play — transport PLAYING, dur=1:38:40.
Serving from frieren on a new port fails: the firewall drops it, the set retries to STOPPED.

**Casting.** `ytcast -pair <code>` redeems the TV code through the lounge pairing API and caches a screen
id; playback is cloud-relayed via bind, port 8009 never touched.

**What wedges it.** A live stream (2026-11-11, jfKfPfyJRdk): the app dropped to ambient mode and answered
nothing afterwards — even VOD vanished with exit 0, because Lounge accepts what the TV never hears.
Recovery needs a physical key press: `/6/input/key`, `/6/powerstate`, `/6/pair/request` all return 403,
and the Steam Link's cecmanager has no CLI and is not running.

**Rule.** VOD only, one cast at a time, opening the YouTube app is the last step — a cast is queued, not
raised (Bloomberg TV stayed on screen; the video played when the app was opened by hand). Stopping the DMR
restores the previous input, which is what makes `media:stop` bring the channel back. The `ytcast` task
allows only not_live/was_live and refuses what it cannot classify — the first guard failed open on
jfKfPfyJRdk, where yt-dlp errors instead of reporting is_live. Pair again when a cast goes silent.
