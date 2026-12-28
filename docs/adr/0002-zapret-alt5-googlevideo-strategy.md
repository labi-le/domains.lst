# 0002: Use Flowseal ALT5 desync for the google.list nfqws2 profile

## Status

Accepted.

## Context

On 2026-12-29 mobile YouTube stopped working while most other traffic kept
working. The phone's YouTube connections went to `googlevideo.com` edge
addresses such as `173.194.160.129-133`,
`173.194.160.161-165`, `173.194.164.81-85`, `74.125.111.129` and
`74.125.104.231`.

Those addresses were listed in `ytbad` by `ytsteer`, so the `pre` chain stopped
steering and returned early for new connections. Later tests showed that the
addresses were not dead at the IP level. With the installed nfqws2 profile,
TLS handshakes to those edges stalled and `ytsteer` classified them as `bad`.

Measurements from the router on live video range requests (`206`, 100 KB to
200 KB) against the same live `googlevideo` URL, using valid source-port classes
from `/root/ytsteer.state`:

| Profile | Formerly bad edges | Good edges | Video URL on bad edge |
| --- | ---: | ---: | ---: |
| production `hostfakesplit:host=www.google.com:ip_id=zero:tcp_ack=-66000:tcp_ts=-600000:tcp_ts_up:tcp_md5` | 0/16 | 8/8 | 0/4 |
| `hostfakesplit` without `tcp_md5` | - | 0/10 (302 responses) | - |
| `hostfakesplit` trimmed to `ip_id=zero:tcp_ts=-600000:tcp_ts_up` | 0/6 | 10/10 | - |
| blockcheckw `wssize` candidate | 0/6 | 0/10 | - |
| generic `fake` + `multisplit` | 0/6 | - | - |
| Flowseal ALT5 `syndata` + `multidisorder_legacy:pos=midsld` | 16/16 | 8/8 | 4/4 |

The production profile still works on already classified edges, but it no
longer passes the edges that `ytsteer` saw as failing. ALT5 passes both the
previously failing and previously working addresses with the same source-port
steering, so this is a strategy problem rather than a permanent set of dead
addresses.

## Decision

1. Replace the `google.list` profile in `/etc/nfqws2/nfqws2.conf` with the
   Flowseal ALT5 desync:

   ```text
   --filter-tcp=443 --filter-l7=tls
   --hostlist=/etc/nfqws2/lists/google.list
   --payload=tls_client_hello
   --lua-desync=syndata --lua-desync=multidisorder_legacy:pos=midsld
   ```

2. Keep `ytsteer` running for now, but source-port steering is no longer the
   load-bearing bypass for `googlevideo`: the clean ALT5 measurement succeeded
   with arbitrary ephemeral source ports and with both `bit2` classes, so ALT5
   itself passes the DPI check that steering was compensating for. `ytsteer`
   remains useful for its other roles: YouTube frontend pinning and rotation,
   QUIC/UDP-443 rejection that forces TCP fallback, and the classification
   fallback if ALT5 stops bypassing the source-port check.
3. Flush `ytbad` after the profile change and let `ytsteer` reclassify the
   previously rejected addresses. With ALT5 they classify normally.
4. Keep the pre-change router config backup for rollback at
   `/root/nfqws-backup-before-alt5/nfqws2.conf`.

## Alternatives

- Keep production `hostfakesplit`. Rejected: 0/16 on formerly bad edges and 0/4
  on the bad-edge video URL in the same test window.
- Remove `tcp_md5` from production. Rejected: 0/10 on the bad-edge matrix.
- Use the blockcheckw `wssize` candidate or generic `fake` + `multisplit`.
  Rejected: 0/6 and 0/6 on the bad-edge matrix, and 0/10 for `wssize` on good
  edges.
- Route `googlevideo` through VPN or WARP. Not needed for this failure: ALT5
  restores the direct path with the existing steering and avoids a permanent
  VPN dependency for video traffic.

## Consequences

- Previously failing `googlevideo` edges work directly with ALT5. Verified:
  `rr2---sn-ixh7yn7e.googlevideo.com` and
  `rr3---sn-2oi5h5-5j.googlevideo.com` return `206` for 100 KB ranges, and
  `www.youtube.com` returns `200`.
- `ytbad` is empty after reclassification; `ytsteer` now has classified entries
  in `ytp0` and `ytp1`, and both `nfqws2-keenetic` and `ytsteer` are running.
  The steering SNAT is now a compatibility fallback rather than a requirement
  for ALT5; removing it would also remove the frontend pin and QUIC reject unless
  those are moved elsewhere first.
- This profile is a behavioral choice tied to current DPI behavior. Recheck it
  with live range requests if `googlevideo` failures return; keep the rollback
  backup until the strategy is confirmed over a longer period.
- The change is router-side only. The repository `nfqws2/` directory contains
  the package init script and `.conf.local`, not the deployed full
  `/etc/nfqws2/nfqws2.conf`; future router rebuilds or package resets must
  preserve the ALT5 profile in the deployed config.
