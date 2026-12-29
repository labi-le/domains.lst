# 0002: Split nfqws2 profiles for googlevideo and YouTube frontend hosts

## Status

Accepted.

## Context

On 2026-12-29 mobile YouTube stopped working. Earlier measurements on the same
day showed that `hostfakesplit` failed TLS on several `googlevideo.com` edges
that ALT5 (`syndata` + `multidisorder_legacy:pos=midsld`) passed. ALT5 was
therefore applied to the whole `google.list` profile.

Later testing showed that ALT5 does not cover the YouTube frontend/API hosts.
Under ALT5, `youtubei.googleapis.com` and `youtube.googleapis.com` timed out,
while `www.youtube.com` still returned `200`. The mobile app needs the API
hosts, so applying ALT5 to `google.list` broke it even though video range
requests worked.

Fresh video URL test (`rr3---sn-aj5go5-5i.googlevideo.com`, `expire` 6 h ahead,
100 KB range requests) on 2026-12-29, using the same URL from a LAN PC
(`192.168.1.3`), the OnePlus phone over Wi-Fi (`192.168.1.208`) and the router:

| Profile | PC live range | Phone live range | Router live range | Formerly-bad edge `74.125.104.231` | `youtubei.googleapis.com` | `www.youtube.com` |
| --- | ---: | ---: | ---: | --- | --- | --- |
| old production `hostfakesplit:host=www.google.com:ip_id=zero:tcp_ack=-66000:tcp_ts=-600000:tcp_ts_up:tcp_md5` | 0/2 (timeout) | 0/1 (timeout) | 0/1 (timeout) | timeout | 405 | 200 |
| `hostfakesplit` without `tcp_md5` | 0/2 (timeout) | 0/1 (timeout) | 0/1 (timeout) | timeout | 405 | 200 |
| Flowseal ALT5 `syndata` + `multidisorder_legacy:pos=midsld` | 2/2 `206`, 100001 B | 1/1 `206`, 100001 B | 2/2 `206`, 100001 B | HTTP `400`, no timeout | timeout | 200 |
| Flowseal ALT12-style `hostfakesplit:ip_id=zero:tcp_ts=-600000:tcp_ts_up` | 0/2 (timeout) | 0/1 (timeout) | 0/1 (timeout) | timeout | 405 | 200 |
| blockcheckw `wssize` candidate | 0/2 (timeout) | 0/1 (timeout) | 0/1 (timeout) | timeout | timeout | timeout |
| generic `fake` + `multisplit` | 0/2 (timeout) | 0/1 (timeout) | 0/1 (timeout) | timeout | 405 | 200 |

Additional host coverage under ALT5 and old `hostfakesplit`:

- ALT5: `www.youtube.com` `200`; `youtubei.googleapis.com` timeout;
  `youtube.googleapis.com` timeout; `youtube-ui.l.google.com` timeout.
- `hostfakesplit`: `www.youtube.com` `200`; `youtubei.googleapis.com` `405`;
  `youtube.googleapis.com` `404`; `jnn-pa.googleapis.com` `404`; `i.ytimg.com`
  `404`; `yt3.ggpht.com` `400` (HTTP reachable).

The failures are profile-specific, not a set of permanently dead edge IPs.
Mobile YouTube failed because the API hostname was routed through the ALT5
profile, which does not pass that host under the current DPI.

## Decision

Split the Google traffic into two nfqws2 profiles:

1. `googlevideo.com` uses Flowseal ALT5:
   `/etc/nfqws2/lists/googlevideo.list` contains `googlevideo.com`.

   ```text
   --filter-tcp=443 --filter-l7=tls
   --hostlist=/etc/nfqws2/lists/googlevideo.list
   --payload=tls_client_hello
   --lua-desync=syndata --lua-desync=multidisorder_legacy:pos=midsld
   ```

2. The rest of `google.list` uses the old production `hostfakesplit` profile.
   `googlevideo.com` was removed from `/etc/nfqws2/lists/google.list`.

   ```text
   --filter-tcp=443 --filter-l7=tls
   --hostlist=/etc/nfqws2/lists/google.list
   --payload=tls_client_hello
   --lua-desync=hostfakesplit:host=www.google.com:ip_id=zero:tcp_ack=-66000:tcp_ts=-600000:tcp_ts_up:tcp_md5
   ```

This keeps ALT5 for video ranges and `hostfakesplit` for `youtubei`, frontend,
thumbnail and player API hosts. The deployment is router-side only; the
repository `nfqws2/nfqws2.conf.local` is not the deployed `nfqws2.conf`.

Rollback backups on the router:

- `/root/nfqws2.conf.split-before` and `/root/google.list.split-before`
  (ALT5-only config before the split)
- `/root/nfqws2.conf.alt5.current` (same ALT5-only config)
- `/root/nfqws2.conf.split-v1`, `/root/google.list.split-v1`,
  `/root/googlevideo.list.split-v1` (the split config)

## Alternatives

- Apply ALT5 to the whole `google.list` again. Rejected: breaks
  `youtubei.googleapis.com` and `youtube.googleapis.com` under current DPI.
- Use only `hostfakesplit` for all Google hosts. Rejected: current
  `googlevideo.com` range requests time out; ALT5 is required there.
- Use the blockcheckw `wssize` candidate or generic `fake` + `multisplit`.
  Rejected: both failed the live video range checks and `wssize` also failed
  the frontend hosts.
- Route YouTube through VPN. Not used: the direct split restores both video
  ranges and API/frontend hosts.

## Consequences

- Verified on the router, LAN PC and phone Wi-Fi path after the split:
  - fresh `googlevideo` range: `206`, 100001 B from PC, phone and router;
  - `www.youtube.com`: `200`;
  - `youtubei.googleapis.com`: `405` (reachable without timeout);
  - `youtube.googleapis.com`: `404`; `jnn-pa.googleapis.com`: `404`;
    `i.ytimg.com`: `404`; `yt3.ggpht.com`: `400` (HTTP reachable).
- `ytsteer` frontend probe now passes both `www.youtube.com` and
  `youtubei.googleapis.com`; it rotated the pinned frontend to
  `142.251.152.120`, reset `frontend.fails` to 0 and stopped logging
  `frontend dead` / `no candidate`.
- `ytsteer` remains useful for frontend pinning, QUIC/UDP-443 rejection and
  classification fallback; ALT5 passes `googlevideo` without requiring valid
  source-port classes, but `ytsteer` still applies its steering rules.
- This split is tied to current DPI behavior. Re-test with a fresh live video
  URL and an API probe if video or the YouTube app regresses; keep the split
  backups until confirmed over time.
- The router `/etc/nfqws2/nfqws2.conf` and hostlists are not managed by this
  repository. A router rebuild or nfqws package reset must restore the split
  profiles and the `google.list` / `googlevideo.list` contents.
