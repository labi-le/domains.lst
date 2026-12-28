# DPI bypass on the router

The OpenWrt box at `192.168.1.1` currently runs zapret2 (`nfqws2-keenetic`,
binary `/usr/bin/nfqws2`, config `/etc/nfqws2`) and `murmur 1.10.0`. Earlier
sections of this file record measurements made on the retired zapret v1
(`nfqws` from `/opt/zapret`) and `mihomo` install; those historical paths are
kept as written.

zapret runs a single `nfqws` with six profiles, matched in order. The one that
carries ordinary web traffic is

```
--filter-tcp=80,443
--hostlist-exclude=/opt/zapret/ipset/zapret-hosts-user-exclude.txt
--dpi-desync=fake multisplit --dpi-desync-split-seqovl=664 ...
```

It desyncs **everything except** the names in that exclude list. A name in the
list gets no bypass at all — which is the whole failure mode below.

## The ISP filters TLS by exact SNI

Not by IP, and not by suffix. Measured 2026-09-26 from `pc`:

| Target | SNI sent | Result |
|---|---|---|
| `18.165.140.41` | `simg-ssl.duolingo.com` | TLS ok, 0.02 s |
| `18.165.140.41` | `d1vq87e9lcf771.cloudfront.net` | handshake timeout, 6 s |
| `18.165.140.41` | `example.cloudfront.net` | TLS alert in 0.02 s — reached the server |
| `52.85.222.97` | `simg-ssl.duolingo.com` | TLS ok, 0.03 s |

The same address answers or hangs depending only on the name in the
ClientHello, and a nonexistent `*.cloudfront.net` name passes, so this is a
list of specific distribution names rather than a block of the CDN.

TCP is never the signal: `connect()` to every one of these addresses succeeds
in 0.01 s. A tool that only checks the port will report the host healthy.

## Two opposite failures, both silent audio

The exclude list can break an app by holding a name **or** by missing one.
Duolingo produced one of each on 2026-09-26.

### Excluded when it needed the bypass — the browser

The web app serves assets from `d1vq87e9lcf771`, `d2pur3iezf4d1j` and
`d1btvuu4dwu627` under `cloudfront.net`, and the ISP filters exactly those SNIs.
`cloudfront.net` sat in the exclude list, so they got no desync and their
handshakes hung. Removing the line and restarting zapret:

```sh
sed -i 's/^cloudfront\.net$/#cloudfront.net/' \
  /opt/zapret/ipset/zapret-hosts-user-exclude.txt
/etc/init.d/zapret restart
```

Measured immediately after, same three names, same addresses: TLS ok in 0.02 to
0.03 s, all three. Revert by deleting the `#`; `/tmp/exclude.bak` holds the
pre-change file until the router reboots.

Collateral was checked, not assumed: `d3js.org`, `www.imdb.com`, `slack.com`,
`www.reddit.com`, `cdn.jsdelivr.net`, `assets.nflxext.com` and `www.amazon.com`
all still complete TLS with the desync now applied to CloudFront.

### Not excluded when desync breaks it — the Android app

This is what actually silenced the phone, and the CloudFront fix did nothing
for it. The app does not use the `.com` CDNs at all. It fetches audio from
`tts-static.duolingo.cn` and images from `simg-ssl.duolingo.cn`, both served by
Alibaba (`Server: Tengine`, `Via: ens-cache*`) out of `43.109.100.0/24`.
`duolingo.com` was in the exclude list; `duolingo.cn` was not, so the generic
profile split their ClientHello — and that CDN answers a mangled handshake with
**plaintext HTTP**:

```
HTTP/1.1 400 Bad Request
Server: Tengine
```

which OpenSSL reports as `WRONG_VERSION_NUMBER`, not as a timeout. Fixed by
adding `duolingo.cn` next to `duolingo.com` in the exclude list. Measured after
the restart: TLSv1.3 in 0.10 s to `43.109.100.186` and `.187`, `curl` 403 from
the CDN root, and the router log flipped to
`exclude hostlist check for duolingo.cn : positive`.

Nothing regenerates the exclude list — no cron entry and no update hook
references it — so both edits survive until someone rewrites the file by hand.

### Telling the two apart

The error shape names the cause, and they are opposites:

| Symptom on 443 | Cause | Fix |
|---|---|---|
| handshake hangs to timeout | ISP SNI filter, no bypass applied | remove from exclude |
| instant `WRONG_VERSION_NUMBER`, plaintext reply | desync applied to a server that cannot take it | add to exclude |

The router's own log settles it without guessing —
`/tmp/zapret+nfqws+3+main.log` prints `exclude hostlist check for <host>` with
its verdict, and
`grep -oE "hostname='[^']*'"` over that file lists the names real clients are
actually asking for. That is how the `.cn` endpoints were found: nothing on the
PC ever requests them.

## The edits get reverted, and by what

Both fixes above were live and verified, and on 2026-10-08 they were gone:
`duolingo.cn` deleted, `cloudfront.net` uncommented, file mtime 17:57. The
failure looked new for a while — the `.cn` hosts then answered with
`SSLV3_ALERT_HANDSHAKE_FAILURE` instead of the earlier plaintext 400 — but the
alert was a symptom of the same cause: desync applied again to a host that
cannot take it. Proving that was cheap: the host rejected **every** SNI,
including `example.com`, which no ISP filter bothers to block.

What reverts it: `/opt/zapret/ipset/zapret-hosts-user-exclude.txt` is
hand-maintained. Nothing cron-like writes it, `/etc/config/zapret` only names
its path, and `/etc/init.d/zapret` never regenerates it — but the **LuCI zapret
app is installed** at `/www/luci-static/resources/view/zapret`, and pressing
Save in it rewrites the ipset files from its own copy. Saving there undoes
every hand edit, and the symptom returns as "Duolingo broke again" with nothing
in the log explaining why.

So: to change the exclude list, either edit the file and restart zapret, or
make the same change in LuCI and restart. Never both — LuCI will clobber the
file one and not warn. Reapply is the same two `sed` lines plus
`/etc/init.d/zapret restart`; the pre-drift copies are kept in `/tmp` on the
router until reboot.

## The script that keeps it applied

The list lives here: `zapret-hosts-user-exclude.txt` maps to
`/opt/zapret/ipset/zapret-hosts-user-exclude.txt` per `AGENTS.md`. The script is
`zapret-exclude-ensure.sh`, installed as `/opt/zapret/exclude-ensure.sh` and
run by hand. It downloads its entries from this repository over HTTPS, from
`raw.githubusercontent.com/labi-le/domains.lst/refs/heads/main/zapret-exclude-ensure.lst`
(`REPO_URL` overrides), so the repo is the only place an entry is edited and
nothing has to be copied to the router. `zapret-exclude-ensure.lst` holds one
entry per line, `+name` to keep, `-name` to comment out an active line:
`+duolingo.com`, `+duolingo.cn`, `+stepfun.ai`, `-cloudfront.net`.

The script is idempotent: it appends only what is missing, comments out only
what reasserts wrongly, and restarts zapret only when it actually changed
something. A failed download is fatal and the exclude list is left untouched —
an ensure that ran on an empty list would delete the entries it exists to
protect. It retries three times, then exits 1 with the URL in the message.

There is no cron entry. The router applies a change when the script is run:

```sh
ssh router '/opt/zapret/exclude-ensure.sh'
```

Verified twice against a real clobber: with `duolingo.cn`, `stepfun.ai` deleted
and `cloudfront.net` reactivated, all three hosts failed TLS; after one run of
the script they handshaked again, and a second run was silent. The router's own
`openssl s_client` is not a usable probe for this — measure from a client
behind the router instead.

One unresolved question, raised by an earlier version of this file's list: it
carried a comment claiming the **active** `cloudfront.net` line is load-bearing,
because a trailing `--hostlist-domains` profile names the three Duolingo hosts
explicitly. That profile is not in `/etc/config/zapret` any more — the only
`--hostlist-domains` left is `discord.media` — so the commented catch-all is
what carries those three hosts now. If that trailing profile is restored, the
`-cloudfront.net` entry should be dropped and the catch-all left alone.

## Alipay, measured 2026-10-10

The app was failing and the domains were unknown, so the classification above
was run over the AliPay set from `blackmatrix7/ios_rule_script` and the
Alibaba-family lists in `v2fly/domain-list-community`. Probing from a client
behind the router separated two different faults that look identical in an app.

With desync applied, most of the family answered with a TLS protocol error —
`UNSOLICITED_EXTENSION`, `INVALID_SESSION_ID`, or a reset — rather than a
handshake. That is the "desync applied to a server that cannot take it"
signature, so the names went into the exclude list. Re-probed with the name
excluded:

| Name | desync applied | name excluded |
|---|---|---|
| `alipay.com` | `UNSOLICITED_EXTENSION` | handshake ok (timeouts are intermittent) |
| `alipay.com.cn` | `UNSOLICITED_EXTENSION` | handshake ok |
| `alipay.cn` | `ConnectionResetError` | handshake ok |
| `alipayplus.com` | `UNSOLICITED_EXTENSION` | handshake ok |
| `alipayobjects.com` | `UNSOLICITED_EXTENSION` | handshake completes, cert mismatch |
| `alipaydev.com` | `UNSOLICITED_EXTENSION` | handshake completes, cert mismatch |
| `alipay-inc.com` | `UNSOLICITED_EXTENSION` | handshake completes, cert mismatch |
| `antgroup.com` | `UNSOLICITED_EXTENSION` | handshake ok |
| `antfin.com` | `UNSOLICITED_EXTENSION` | handshake completes, cert mismatch |
| `antgroup-inc.cn` | `UNSOLICITED_EXTENSION` | handshake ok |
| `alipay.net`, `alipay.hk`, `alipay-eco.com` | timeout | timeout |
| `myalicdn.com`, `ialicdn.com`, `alibaba.com` | timeout | timeout |
| `alibaba-inc.com`, `ifaa.org.cn`, `sinopayment.com.cn` | timeout | timeout |

Two lessons worth keeping:

- **A cert mismatch is a success here.** `CERTIFICATE_VERIFY_FAILED` means the
  handshake completed and only the leaf does not cover the probed hostname; the
  failure being chased is the protocol error, not naming.
- **One probe is not evidence.** `antgroup.com` handshook once while its
  neighbours on the same address `110.75.130.45` failed, so it was left
  unexcluded as a control; every later probe returned
  `UNSOLICITED_EXTENSION`, and excluding it fixed it. A single result — in
  either direction — is noise on these paths.

The second fault is reachability, and exclusion does not touch it: the names in
the last two rows time out **with and without** the exclusion, so no entry buys
anything and they were dropped back out of the list. Their addresses are in
China and the path to them is intermittent in both states; the lever for them is
routing (the foreign VPN list), not zapret. The same intermittent timeout shows
up on names that handshake, which is why the table says so rather than claiming
a clean win.

## Still broken, same mechanism

`aws.amazon.com` times out in TLS exactly like the audio CDNs did. It matches
`amazon.com`, which is a separate entry in the same exclude list, so it is
excluded from the bypass for the same reason. It was broken before this change
and is untouched by it. Removing that entry would fix it the same way; it was
left alone because nobody asked for it.

## YouTube, measured 2026-11-10

This section is about `nfqws2`, not the `nfqws` described above: the router runs
zapret2 v1.0.6 from `/usr/bin` with `/etc/nfqws2`, so the `/opt/zapret` paths
and the `zapret-hosts-user-exclude.txt` procedure still apply only to the
retired v1 install.

Method: replace the one profile that carries `*.googlevideo.com` (a temporary
first-match profile in `nfqws2.conf`), restart the service, then pull 1-2 MB
ranges from live `videoplayback` URLs through the router from a LAN client.
Arms run interleaved in rounds so slow drift cancels out. TCP connect always
succeeds; a failed sample is a ClientHello sent with no ServerHello ever
arriving, and the same URL works again on a later attempt.

| Strategy | ok |
| --- | --- |
| production: `hostfakesplit:host=www.google.com:ip_id=zero:tcp_ts=-600000:tcp_ts_up` | 73/174 (42%) |
| same + `nofake2` (leading fake only) | 38/81 (47%) |
| same + `nofake2:midhost=midsld` | 59/111 (53%) |
| same + `nofake2:repeats=4` | 53/111 (48%) |
| same + `repeats=8` | 9/18 (50%) |
| same + `nofake1` (trailing fake only) | 0/45 |
| `hostfakesplit` with the fooling args dropped | 0/18 |
| `fake` + `multisplit` / `seqovl`, any blob (`tls_google`, `tls_max`, `stun`) | 0/54 |
| `multisplit` alone, `oob`, `syndata`, `fakeddisplit` | 0/48 |
| no desync at all | 0/36 |

Three conclusions:

- The leading fake is the whole bypass. `nofake1` removes it and nothing gets
  through; every variant that keeps it lands near 50%.
- Anything that mutates the real ClientHello - `seqovl`, a plain split,
  `syndata`, `oob` - fails outright against Google regardless of the fake, so
  those families are not candidates for `googlevideo` no matter what they do
  for other sites.
- The spread between 42% and 53% is inside the noise at n=75 (about ±11 points
  at 95%), so there is nothing to gain by editing `nfqws2.conf`. The installed
  strategy is already the one that works; the other half of the connections is
  dropped upstream.

The failures are per connection, so retries hide them: 10 single requests
completed 5 times, the same 10 with `curl --retry 3 --retry-all-errors`
completed 9. That is the "works every other time" symptom.

At the time of this measurement, routing `googlevideo` around the filter through
`awg2` (an awg interface since removed) worked but was slow: 5 of 6 requests
completed at 0.35 MB/s median, so the tunnel is not a substitute for video
traffic.

zapret2 v1.0.7 (2026-11-05) adds `!`-exclusions in hostlists and flowtable
detection for hardware offload. No new desync functions, so an upgrade changes
none of this.

Separate finding: the repo's `nfqws2/init.d` sources `/etc/nfqws2/nfqws2.conf.local`,
but the init script installed on the router does not, so the `.рф` profile
recorded in `nfqws2/nfqws2.conf.local` is not active.

## Community strategies, checked 2026-11-10

Where the strategies people actually run live:

| Repository | What is inside |
| --- | --- |
| `nfqws/nfqws2-keenetic` | the package itself: binaries, `init.d`, default `nfqws2.conf`, docs |
| `rndnaame/nfqws-menu`, `dea1hwatcher/nfqws-menu-openwrt` | installers plus a `strategies/nfqws2/` pack: whole configs named after their authors, all derived from Flowseal |
| `Flowseal/zapret-discord-youtube` | the source: `general (ALTn).bat` for zapret1, the de-facto standard set |
| `klaymm/nfqws2-flowseal` | the same set auto-converted to nfqws2 by `dev/flowseal2nfqws.py`, with `docs/strategies.md` explaining every mapping |
| `zemidala/nfqws2-strategies` | per-provider database, one JSON per AS number, entries validated by a GitHub Action and confirmed per user |
| `Omn1z/nfqws2-keenetic-strategy-selector`, `rangerxxyy/Xmenu`, `Sxlenium/zapret-keenetic-converter` | menus and converters around the same strategy sets |

The per-provider database has no file for SkyNet (`AS35807`), so the closest
entries are the other St. Petersburg providers - which are all `hostfakesplit`
with `host=ya.ru`/`ad.adriver.ru` and `tcp_md5`. Measured here:

| Strategy taken from the packs | ok |
|---|---|
| `hostfakesplit:repeats=4:tcp_ts=-600000:tcp_md5:host=ya.ru` (AS35539/AS51973) | 0/45 |
| `hostfakesplit:repeats=4:tcp_ts=-600000:tcp_md5:host=ad.adriver.ru` (AS35539) | 0/45 |
| `multisplit:pos=1:seqovl=1:seqovl_pattern=tls_clienthello` (AS35539) | 0/45 |
| `fake:blob=tls_max:tcp_ack=-66000:tcp_ts_up:tls_mod=rnd,dupsid,padencap` + `multisplit:pos=sniext+4` (AS51570) | 9/24 |
| `syndata` + `multidisorder_legacy:pos=midsld` (Flowseal ALT5) | 54/90, then 43/90 against 42/90 |
| `syndata:repeats=8` + `multidisorder_legacy:pos=1,midsld` | 16/45 |
| `hostfakesplit:host=www.google.com:ip_id=zero:tcp_md5` | 11/24 |
| `hostfakesplit:host=www.google.com:ip_id=zero:badsum` | 10/24 |
| `hostfakesplit:host=www.google.com:midhost=host-2:seqovl=sniext+3:seqovl_pattern=tls_max:badsum:tcp_md5:tcp_ts_up` | 13/24 |
| `circular` cycling hostfakesplit / padencap / md5, `fails=2:retrans=2` | 20/45 |

Nothing here beats the installed profile by more than noise, and the
per-provider entries for the neighbouring St. Petersburg networks do not work at
all on SkyNet.

### The fooling is what keeps the fake harmless

Isolating the fooling arguments of the production profile:

| Fooling on `hostfakesplit:host=www.google.com` | ok |
|---|---|
| `ip_id=zero` only | 0/45 |
| `ip_id=zero:tcp_ack=-66000` (badseq, client stack independent) | 19/45, 17/45 |
| `ip_id=zero:tcp_ts=-600000:tcp_ts_up` (production) | 19/45, 23/45 |
| `ip_id=zero:tcp_ack=-66000:tcp_ts=-600000:tcp_ts_up:tcp_md5` | 25/45 |

The fake carries the real sequence number, so it only works if the server throws
it away: `ip_id=zero` changes the IP header, not the segment, and on its own that
is worth nothing. `tcp_ts` makes the server drop it through the RFC 1323
timestamp check, but only for clients that send the timestamp option - Windows
does not, and `zapret-lib.lua` silently does nothing in that case, which lands the
client in the "no fooling" row. `tcp_ack=-66000` and `tcp_md5` need no client
support and measure the same as `tcp_ts` here.

So the profile now carries `tcp_ack=-66000:tcp_md5` next to `tcp_ts` and no longer
depends on the client's TCP stack:

```
--lua-desync=hostfakesplit:host=www.google.com:ip_id=zero:tcp_ack=-66000:tcp_ts=-600000:tcp_ts_up:tcp_md5
```

Deployed 2026-11-10, on the `google.list` profile in `/etc/nfqws2/nfqws2.conf`
(backup: `nfqws2.conf.bak.<timestamp>`). Verified after the restart: service
running, `youtube.com` 200, `google.com` 200, `github.com` 200, `googlevideo`
6/12 with 4.7 MB/s median on the ones that pass. The combined variant is the
only arm that went above the ceiling (25/45, still inside noise), so this is
about covering clients without TCP timestamps, not about raising the rate.

## Retest 2026-12-06

Same setup, three weeks later. `googlevideo` still passes on 6-7 of every 8-12
range requests, but the failures now return in about 0.1 s instead of sitting on
a silent 8 s timeout - the extra `tcp_ack`/`tcp_md5` fooling makes the server
answer with a reset instead of nothing, so the player retries immediately.

What was tried this round and did not work:

- **Fail-fast RST through the `circular` orchestrator.** The idea was to have
  `standard_failure_detector` notice the retransmitted ClientHello and send an
  RST after one or two retransmissions (`circular:fails=99:retrans=1:reset=1`),
  turning a stall into an immediate reconnect. nfqws2 v1.0.6 does not run it:
  the debug log has no `circular` or `standard_failure_detector` lines at all,
  and with a deliberately silent server the only output is
  `nfq_handle_packet result -1, errno 0 : No error information`. The connection
  stalls for the full timeout. Not usable in this build.
- **QUIC.** Forced HTTP/3 to `googlevideo` (`curl --http3-only`) times out on
  every cache, while `www.google.com` and `i.ytimg.com` complete a QUIC
  handshake, so the ISP drops QUIC to the video hosts specifically. Phones try
  QUIC first and fall back; nothing zapret does changes that (the router now
  rejects it fast instead, see the steering section).
- **Routing YouTube through the VPN** was measured and works (6/6 ranges,
  2.7-5.0 MB/s, RTT 32 ms), but was rejected in favour of keeping the work at
  the zapret level, so `custom-set.txt` and the `vpn` rule set are unchanged.

## Retest 2026-12-12

A bad window again: about half of the `googlevideo` connections stall for the full
8 s. `nfqws2-keenetic` was upgraded 1.3.2 -> 1.5.3 (nfqws2 v1.0.6 -> v1.0.8);
`/root/nfqws-backup-132/` holds the old binary, lua and configs. The production
profile was left untouched and keeps working across the upgrade.

### Strategy corpus, blockcheckw

[blockcheckw](https://github.com/rcd27/blockcheckw) v0.12.1 (arm64) was run on
the router, at the choke point, with the production service stopped for the
duration. `status` calls both the googlevideo host and `youtube.com`
`sni_blocked` (`dns_spoofed: false`). `scan` covered 8648 TLS 1.2 strategies
(397 working) and 4330 TLS 1.3 strategies (20 working); `check` verified 5 of
130 candidates, all TLS 1.2.

The catch: `check` runs its byte axis on the host root, and the googlevideo root
answers with a 1.5 KB 404, so those passes are page-sized transfers, not video
ranges. Ported to our profile shape and measured on 1 MB ranges, interleaved
with production in the same windows:

| arm (google.list profile) | block A | block B | median speed |
|---|---|---|---|
| `wssize:wsize=1:scale=6` + `fake:fake_default_tls:ip_ttl=1:tls_mod=rnd,dupsid,padencap` + `multidisorder:pos=midsld` | 9/30 | 15/30 | 1.9 MB/s |
| `wssize:wsize=1:scale=6` + `fake:0x00000000:badsum` + `multisplit:pos=midsld` | 8/30 | - | 1.9 MB/s |
| `fake:0x00000000:tcp_ack=-66000` + `fake:fake_default_tls:tls_mod=rnd,dupsid` + `multidisorder:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1` | 7/30 | - | 3.8 MB/s |
| production `hostfakesplit:host=www.google.com` with the extra fooling | 5/30 | 15/30 | 3.8 MB/s |

Combined over 60 samples the best candidate reaches 40% against production's
33%, and its speed is below the 2 MB/s bar. No winner; production was kept.

### Flowseal 2.0.0 strategies

- `ALT12-2.0` trims the fooling to `tcp_ts` + `ip_id` and scores 4/15 against
  production's 9/15 in the same window: the `tcp_ack=-66000` and `tcp_md5`
  options are load-bearing.
- `ALT14` verbatim scores 0/3 in a window where production scores 1/3 -
  inconclusive rather than a verdict. `fake_default_tls` is a built-in nfqws2
  blob registered from C (`nfq2/nfqws.c`, constant in `nfq2/params.c`), present
  in every tagged release back to v0.5, so no blob substitution is needed; the
  earlier note that it was missing from v1.0.8 was wrong.
- The "Youtube WS" modes load and run on v1.0.8 without Lua errors, and
  `wssize_first_retry` does reset the first connection, in 39 ms as designed.
  With `--retry 3 --retry-all-errors` all three variants still score 0/20:
  after the reset the hostname sits in the ipcache, the retry's SYN matches
  the profile, and `wssize:wsize=1:scale=1` rewrites the client window from
  64240 to 1 (`wsize_rewrite` in the debug log), after which the server goes
  silent and each retry burns its full 12 s. The family is unusable in this
  topology.
- `wssize_fixer`, the new upstream Lua function (master only: 12 feature commits
  landed after v1.0.8, including this one), was ported as a standalone Lua file
  and loads on v1.0.8, but scores 0/30: it needs the hostname at SYN time and
  this topology does not feed `--ipcache-hostname`.

### Fail-fast RST: not available

The idea was to have a failure detector reset a stalled connection after one or
two retransmissions, so the client retries in ~0.3 s instead of waiting out its
timeout. With server replies dropped before nfqws2 (a temporary nft rule at
priority -190, counters confirmed) every arm - production,
`circular:retrans=1:reset=1`, `retrans=2`, and the native
`--hostlist-auto-retrans-reset=1` - times out at 12 s. The debug log shows
`circular` running on the retransmitted ClientHello with no errors, but the
`standard_failure_detector` lines and the RST never appear. `hostlist-auto`
cannot fire either for a name that is already in an include hostlist.

### Why ~50% is the ceiling

40 fresh sequential connections to the same host: 21/40 succeed, with 27 runs
against 20.9 expected for independent draws and lag-1 autocorrelation -0.33.
Outcomes alternate more than chance; there are no time bursts. The DPI decision
is per connection (its own hash of the flow), so a fresh retry flips the result
immediately and waiting does not help. Across the ~13k strategies scanned by
blockcheckw and the arms tested by hand, none moved the per-connection odds.

Client retries recover everything: with `curl -L --retry 3 --retry-all-errors`
production reached 20/20 in the same window, paying 12 s for every stalled
attempt (median time to success 13.3 s). The lag is the client's TCP timeout,
not the desync, and nfqws2 has no way to shorten it - the RST detectors above
never fire.

### The conf.local patch is inert

`nfqws2/init.d` in this repository is upstream v1.3.1 plus a local patch that
sources `$CONFFILE.local` and adds `NFQWS_ARGS_LOCAL`. Upstream never did: the
1.3.x scripts source `$CONFFILE` plus an optional `$CONFFILE.run`, while 1.5.3
sources `$CONFFILE` plus `$RUNFILE` (`/var/run/nfqws2.conf.run`), and the
router has run upstream scripts throughout. The `xn--p1ai` profile in
`nfqws2/nfqws2.conf.local` has therefore never been applied. Moving it into
`NFQWS_ARGS_CUSTOM` would be a new change to live behaviour, not a restore; it
was left alone.

## Retest 2026-12-13: the external record

ntc.party and Flowseal 2.0.0 were surveyed for anything that beats the ~50%
per-connection ceiling. Nothing does.

- ntc.party reproduces the symptom word for word ("пробиваются рандомно с ~50%
  вероятностью", t26415/196). Every "95 из 100" claim there measures a 31-byte
  response at 0 KB/s (screenshot in t26445/34); nobody reports numbers on
  megabyte ranges. The forum's own conclusion is "wait 24 h" and "only warp/vpn".
- Flowseal has nothing newer than 2.0.0. Its `Youtube WS` mode is the only
  YouTube-specific mechanism in the project, and a corrected OpenWrt port
  (`ip_id=rnd`, `--ipcache-hostname=1`, lua-inits first, full-flow queue, plus
  the forum's nftables `tcp window set 65535` restore and the `--out-range=n5-`
  cutoff variants with and without `wssize_first_retry`) delivered zero bytes:
  0/48 attempts against production's 8-10 of 10 rounds. The pcap shows the
  window restore working - the client's ACK carries 32256, the server sees a
  64 KB window - and the transfer still dies, so the window is not what limits
  this path.
- The queue on this router is bounded by design: the init script queues
  `connbytes 1:64` outbound and `1:15` inbound packets per connection and then
  lets the flow out. Replacing that with a full-flow queue for 443 changes
  nothing measurable.
- The failure is per flow, not per destination. Five concurrent connections to
  one cache IP (173.194.160.131) in the same second gave 12 of 25 successes,
  and every `rr*---sn-*` name carries exactly one A record while a real
  playback uses one of them - there is no set of bad IPs to filter in DNS. A
  failing attempt hangs either before the SYN-ACK (router-local runs,
  `connect 0.000 s`) or after it with the ClientHello unanswered (from the LAN,
  `connect 0.033 s`, `appconnect 0`), and a retry to the same IP succeeds in
  0.24 s. nfqws2 cannot shorten that wait - the RST detectors never fire.
- Removing `tcp_ack=-66000` (the noack suspect from the 2026-12-06 DPI update
  report) changes nothing: 7/10 rounds against production's 8/10.

## Source-port steering, 2026-12-13

The per-flow randomness of the retests above had a rule. For a fresh TCP flow
to a `googlevideo` edge the ISP checks bit 2 of the *wire* source port against
a value derived from the destination and silently drops the flow when they
disagree:

    bit2(p) = (p >> 2) & 1      pass iff bit2(src_port) == C(dst_ip, block)
    block   = src_port >> 6

`C` is not global: one of two complementary classes per destination IP,
flipped per 64-port block, so a port guess matches half the time - the ~50%
seen all along. An IP's class cannot be predicted from its address; it is
probed by TLS probes to a fixed fake name forced to that IP with `--resolve`
and `--local-port`. A pass answers in 0.085-0.135 s, a drop is silence (see
"How the daemon works" below). Because the decision is per flow and per
destination, every earlier "random" result was deterministic: `C` was
unchanged and each retry landed in another block.

Steering chooses the wire port only; nfqws2 still fabricates the ClientHello
and stays required (with it stopped the same steered flows fail 0/8). The
table is `table inet ytsteer` with five sets (`yt4` and `ytui` dns feeds,
`ytp0`/`ytp1` the two classes, `ytbad` unusable): `pre` (mangle-10) marks each
new LAN flow to a classified edge with `numgen inc mod 8N` (N usable blocks),
and `post` (srcnat-1) SNATs the matching class to one of the 8 four-port
chunks of the block, each chunk's `bit2` correct by construction. The mark
selects both the block and chunk, using all 32 good-bit ports per block and
class (512 ports per class across 16 blocks). Deployed to the router on
2026-12-17 together with removal of the old set on reclass and the 60 s
strike spacing. After redeploy, 70 rapid connections to one live edge all
passed; conntrack showed class0 using 172 of 512 ports and class1 using 120
of 512 ports, above the old 64-port ceiling. Addresses come from dnsmasq via
`nftset=/googlevideo.com/4#inet#ytsteer#yt4` for the video hosts and
`nftset=/youtube.com/youtubei.googleapis.com/ytimg.com/ggpht.com/youtu.be/4#inet#ytsteer#ytui`
for the UI hosts; the daemon polls `yt4`, classifies new edges and refreshes
the table every 60 s. `/usr/bin/ytsteer install` copies the script there if
needed, writes both lines, installs and enables `/etc/init.d/ytsteer` with
two respawned procd instances (`ytsteer` and `dnsdelay` for the `nfqws2`
queue 301 helper), and seeds the set (`status`, `refresh`, `remove`,
`uninstall` are the rest). Stopping the service deletes the nft table,
including the `dnsdelay` queue chain. The script is `ytsteer.sh` here.

A fresh DNS answer lands in `yt4` before its IP has a class. The first TCP
connection can arrive before the daemon finishes the 0.3 s classification
probe, so steering cannot choose a port yet. Previously that flow went out
unsteered and on the wrong bit hung for the full client timeout (measured: 6 s
failure, retry after classification 206 in 0.13 s). The `pre` chain now ends
the `@ytp0` and `@ytp1` rules with `return`, leaves `@ytbad` unsteered with its
own `return`, and drops any remaining TCP 443 SYN to `@yt4`. The drop is the
fallback: a second `nfqws2` instance on queue 301 holds DNS responses whose
payload contains `googlevideo` for 400 ms, so the watcher finishes
classification before the client receives the A record. The first SYN then
gets the mark and SNAT immediately. Measured on a fresh edge: DNS reply 416 ms,
HTTP 206 with connect 0.058 s and total 0.20 s, drop counter unchanged. If
that helper is stopped or classification misses the window, the drop path
costs one SYN retransmit (~1 s); RST was rejected because live streams open
fresh edges continuously and each reset surfaced as a playback stall.

QUIC to the video and UI hosts is dropped by the ISP and cannot be steered:
with the reject lifted, QUIC passed 1/16, 1/8 and 1/8 ports across three
64-port blocks, the last two being the exact chunks that carry TCP, and 0/12
with nfqws2 stopped, while `www.cloudflare.com` QUIC answers 200. The `pre`
chain therefore rejects UDP 443 to `@yt4` and `@ytui` with ICMP
port-unreachable: the client fails in about 6 ms and moves to TCP instead of
probing H3 for 4-8 s. Measured after enabling it: H3 to a steered
`googlevideo` IP rejected in 6 ms, TCP video 6/6 at 0.12 s.

Measured the same day: 40/40 steered ranges, 16/16 controls matching the rule
both ways, 6/6 concurrent flows on distinct ports and blocks, 90.43 MiB in
61 s, no collateral (youtube, ytimg, github, google all 200). Each minute the
daemon probes both reference IPs; if every block fails it deletes the table
and traffic fails open to plain masquerade, never steering on a guess.

Tuned 2026-12-14: probe timeout 2 s, a race between the two bit probes with
early exit, up to 8 new edges classified in parallel per 2 s tick (0.3 s
while a backlog lasts), refresh in a background subshell, and `ytbad` only on
the second failure within 10 min, at least 60 s after the first (a 1 s timeout
had marked three blocks down on a transient, hence 2 s; a 1 s client retry no
longer burns the second strike). Mechanics and measurements are in "How the
daemon works" below.

### How the daemon works

**Probe.** One TLS handshake to a chosen IP from a chosen source port:

    curl -sk -o /dev/null --max-time 2 \
      --resolve "steer.googlevideo.com:443:$ip" --local-port "$port" \
      -w '%{http_code} %{time_total}' "https://steer.googlevideo.com/"

The SNI is fixed (`steer.googlevideo.com`). `score_probe` reads the HTTP code
and curl exit status: an HTTP response is a pass; `000` with exit 28 is a
timeout and a drop; `000` with exit 35, 52 or 56 is a connection reset and
counts as a pass; exit 45 (`--local-port` busy or in TIME_WAIT) is a local
bind collision and moves to another port; every other exit status returns
`u` and never assigns a class. A SYN-only probe does not work: on some edges
the bad bit lets the SYN through (connect in 0.039 s) and only the ClientHello
stalls, on others the SYN itself is dropped.

**Slots.** A 64-port block holds 32 ports per bit: `b + bit*4 + 8*(j/4) +
j%4`, `j = (slot + n) % 32`, `n = 0..7`. A collision (`rc` 45) advances to
the next slot; eight collisions in a row return `u` (unknown, retried on the
next pass). `probe` prints the curl exit status as a third field, so a bind
failure is never confused with a reset or a silent drop.

`--max-time` must be an integer: curl 8.22 on OpenWrt truncates `0.6` to `0`
and returns `000` almost instantly with exit 28. `score_probe` reads that as a
timeout drop, so a live edge would look dead. Classification therefore uses
`CLASSIFY_TIMEOUT=1`; the pass path answers in 0.06-0.2 s, so the timeout only
bounds the failing bit.

**SNAT port pool.** A 64-port block has 32 ports for each bit, arranged as 8
four-port chunks per bit. Each chunk is four consecutive ports with the same
`bit2`, so all 8 chunks of a bit are valid SNAT targets. Marks cycle over
`8N` values (`N` usable blocks): the mark and the matching `@ytp0`/`@ytp1`
rule select one block/chunk, and `post` SNATs into that chunk's 4-port range.
With 16 blocks that is 128 marks and 8 chunks x 4 ports x 16 blocks = 512
wire ports per class. The one-chunk-per-block table exposed only 64 ports per
class. A burst of short connections filled them into the ~60 s TIME_WAIT and
new flows failed or stalled until the entries expired.

**New edge.** `pick_pair` takes one usable block from `STATE`, index:
`last_octet % ok_blocks`. Probes for bit 0 and bit 1 run in parallel and
exchange results through `/tmp/ytcls.<pid>.<ip>.{0,1}`; the parent polls
every 50 ms, the first pass wins, the losing probe is killed. Class =
winning bit xor `g`; no pass on either bit is `bad`, and a second `bad` at
least 60 s later and within 10 min moves the IP to `ytbad` for 30 min
(`/root/ytsteer.bad` keeps the strikes). The losing probe must not be cleaned
up from a background job:
a `( sleep 3; rm ... ) &` inside `classify_ip` inherits the command
substitution's stdout and holds the caller for the whole sleep, which cost
3 s per classification before it was removed.

**Events.** `nft monitor` streams into a per-daemon FIFO
(`/tmp/ytsteer.<pid>.fifo`); an `add element inet ytsteer yt4` line wakes a
discovery pass immediately instead of waiting for the 2 s tick. The read end
stays open for the whole `while` loop, including the discovery body, so
`nft monitor` never writes without a reader. The FIFO, monitor pid and refresh
pid carry the daemon pid so a restart cleanup cannot remove the new daemon's
files. A `mkdir`
lock keeps the event watcher and the timer from classifying the same batch
twice; staleness is measured with `date -r`, because the router has no `stat`
applet. A pass skipped on a held lock sets `/tmp/ytsteer.pending`, and the
daemon loop reads that file instead of `PENDING`, which the watcher subshell
cannot propagate. The 2 s tick is the fallback for anything the file missed.
Each tick reads the whole table once with `nft list table inet ytsteer`,
parses all five sets in one `awk` call, and passes that snapshot to discovery
instead of the table existence check plus four `nft list set` queries.
Measured on the router: 36 ms per tick before, 22 ms after.

**Bootstrapping `g`.** When no classes exist one reference IP is probed
across all 16 blocks on both bits; a consistent block is stored as `ok` with
its `g`, and fewer than 4 `ok` blocks reject the attempt.

**Refresh.** Every 60 s (30 ticks of 2 s), in a background subshell, two
reference IPs (one per class, from `/root/ytsteer.ipmap`) probe each block:

- ref0 passes bit `g` and ref1 passes bit `1-g`: `same`;
- one passes only the opposite bit: that IP changed class (`reclass`, removed
  from the old ytp set before being added to the other);
- both flip: the block's `g` flips and the rules are rebuilt;
- neither answers: the block is marked `down` and excluded from `numgen inc
  mod N` and the SNAT rules; if all blocks are down or none usable remain
  the table is deleted (fail-open) until a later cycle re-learns it;
- a WAN address change re-applies the rules with the new address;
- a table deleted from outside is recreated on the next tick.

**Files.** `/root/ytsteer.state` (block -> `g`, ok/down), `/root/ytsteer.ipmap`
(IP -> class, kept 2 h), `/root/ytsteer.bad` (strikes, 10 min),
`/tmp/ytcls.*` (classification race), `/tmp/ytsteer.<pid>.fifo` and
`/tmp/ytsteer.<pid>.mon.pid` (event watcher),
`/tmp/ytsteer.<pid>.refresh.pid` (background refresh), `/tmp/ytsteer.pending`
(pending discovery). New classes append to
`ipmap`; restores do not rewrite it, and `ipmap_prune` rewrites the file only
when an expired or duplicate row is present. The loop wakes every 2 s, or
0.3 s while `yt4` holds more than `MAXIP` (8) unclassified addresses.

**Timings (2026-12-14).** A fresh valid edge reaches `ytp0`/`ytp1` in
0.5-0.8 s from the `yt4` insert (was 3.3-4.3 s with the 2 s tick), of which
0.12-0.5 s is classification; an invalid one is `bad` in ~1.1 s and lands in
`ytbad` on the second attempt. Refresh is ~5 s and does not block discovery.
Steady state: 6/6 ranges at 0.25 s, page 200, RSS 1.3 MB, daemon CPU ~0.55%.

Limits: a client bypassing the router's DNS never enters `yt4` and is not
steered; the model is IPv4-only (AAAA filtered); `C` drift is rewritten by the
next refresh; 16 blocks x 8 chunks x 4 ports = 512 concurrent NAT ports per
class (the older 4-port-per-block layout exposed only 64; bursts filled them
into 60 s TIME_WAIT and stalled new flows). Rollback is
`/usr/bin/ytsteer remove` (stops the daemon, deletes the table, reverts the
dnsmasq lines). A Lua RST watchdog prototype kept off-repo was not deployed:
nfqws2 cannot send the reset reliably.

## Dead Google frontend range (2026-12-16)

Phone YouTube stopped while the rest of the network worked. The phone held
several TCP connections to `172.217.112-119.4:443` in `SYN_SENT`; those
addresses answered no SYN-ACK from the LAN either. They are the current A
records for four YouTube API names:

```
youtubei.googleapis.com
youtube.googleapis.com
youtubeembeddedplayer.googleapis.com
jnn-pa.googleapis.com
```

Google Public DNS over DoH returned the same range, so this was not local DNS
interception. A different Google frontend, `142.251.152.4`, serves all four
names: TLS completes in 0.04 s and `POST /youtubei/v1/player` answers HTTP 400
in 0.09 s. `142.251.150.155` also worked; `.150.4` failed intermittently and
was not used.

The router maps the four names to `142.251.152.4` in `/etc/dnsmasq.conf`
(appended after the `ytsteer` `nftset=` lines):

```sh
address=/youtubei.googleapis.com/142.251.152.4
address=/youtube.googleapis.com/142.251.152.4
address=/youtubeembeddedplayer.googleapis.com/142.251.152.4
address=/jnn-pa.googleapis.com/142.251.152.4
```

`/etc/dnsmasq.conf` is included by the generated dnsmasq config, so these
survive reboots. `/etc/init.d/dnsmasq reload` did not pick up the change:
SIGHUP does not re-read `/etc/dnsmasq.conf`. A full
`/etc/init.d/dnsmasq restart` was required; afterwards all four names resolved
to `142.251.152.4` and the phone's `SYN_SENT` storm to `172.217.*` stopped.
`142.251.152.4` is already in the `ytui` set, so QUIC to it stays rejected and
clients fall back to TCP.

The phone can keep its old DNS answer for the record TTL (about 3 minutes).
Toggling Wi-Fi or reopening the app forces a fresh lookup. The override is
hardcoded to a Google frontend and should be revisited if that IP stops
answering; check the DoH A records first.

`/usr/bin/ytsteer remove` does not remove these `address=` lines; it only
strips the `ytsteer` `nftset=` lines. To roll back, delete the four `address=`
lines from `/etc/dnsmasq.conf` and restart dnsmasq.

Rechecked 2026-12-17: `172.217.112-119.4` still answered no TCP from the
router (0/40) or LAN (0/24), while `142.251.152.4` and `142.251.150.155`
answered. The phone held about 60 flows to the dead range in `SYN_SENT`.
Public DNS still returned the dead range for ten uncovered names:

```
www.googleapis.com
play.googleapis.com
android.googleapis.com
firebaselogging.googleapis.com
firebaselogging-pa.googleapis.com
youtube-analytics.googleapis.com
youtube-analytics-pa.googleapis.com
fcmregistrations.googleapis.com
identitytoolkit.googleapis.com
securetoken.googleapis.com
```

All ten completed TLS against `142.251.152.4` (HTTP 404 on root). The router
still overrides only the four names above. Avoid a broad
`address=/googleapis.com/...`: it would also send healthy `oauth2`,
`safebrowsing`, `fcm` and `storage` endpoints to one fixed frontend. Add
explicit `address=` lines per name when needed.

## Second dead frontend range (2026-12-19)

PC YouTube failed again. The PC held `SYN_SENT` to
`142.251.152.4` and `142.251.157.4`, the A records for `www.youtube.com`.
Public DNS returned the same answers, so this was not local DNS. From the
router only `142.251.151.4` accepted TCP in the whole `142.251.150-157.4`
range, and it stalled TLS for YouTube SNI; `142.251.150.155` served all the
name set with normal TLS and HTTP codes:

```
www.youtube.com            200
youtube.com                301
m.youtube.com              302
music.youtube.com          200
youtubei.googleapis.com    405
youtube.googleapis.com     404
youtubeembeddedplayer.googleapis.com  404
jnn-pa.googleapis.com      404
```

`accounts.youtube.com`, `consent.youtube.com` and `m.youtube.com` returned
the same codes and redirects on `142.251.150.155` as on their old IPs, so
the blanket `youtube.com` override changes no response.

The frontend IP is now managed automatically by `ytsteer`. It keeps the
current value in `/root/ytsteer.frontend` and rewrites this marked block in
`/etc/dnsmasq.conf`:

```sh
# ytsteer-frontend begin
address=/youtube.com/<ip>
address=/youtubei.googleapis.com/<ip>
address=/youtube.googleapis.com/<ip>
address=/youtubeembeddedplayer.googleapis.com/<ip>
address=/jnn-pa.googleapis.com/<ip>
# ytsteer-frontend end
```

Do not move those lines into a separate `conf-file=`. On 2026-12-19 moving
them to `/etc/ytsteer-frontend.conf` took DNS down: dnsmasq runs under
`/sbin/ujail` with a read allowlist that includes `/etc/dnsmasq.conf` but not
the new file, so it logged `cannot read /etc/ytsteer-frontend.conf: No such
file or directory`, failed to start and crash-looped. Restoring the backup
brought DNS back; the block belongs directly in `/etc/dnsmasq.conf`.

`frontend_check` runs at daemon start and after every background refresh
(about 60 s). It probes the pinned IP with `www.youtube.com` and
`youtubei.googleapis.com` SNI. One failed check logs
`frontend dead ip=<ip> fails=1` and keeps the IP. A second failure rotates:
`frontend_candidates` collects A records for `s.ytimg.com`, `yt3.ggpht.com`,
`youtube-ui.l.google.com`, `wide-youtube.l.google.com`, `i.ytimg.com`,
`www.gstatic.com`, `www.google.com` and `play.googleapis.com` through
`nslookup` on `127.0.0.1`, falling back to `https://dns.google/resolve` when
local lookup is empty. Up to 16 candidates are probed against both SNI. The
first one that answers is installed:

- `/etc/dnsmasq.conf` is rewritten with the marked block above and validated
  with `dnsmasq --test` before replacing the file;
- dnsmasq is restarted only when the file changed;
- `/root/ytsteer.frontend` is updated;
- `nft flush set inet ytsteer ytui_pin` and `nft add element` replace the
  pinned address, and `apply_rules` rejects UDP/443 to `@ytui_pin` in the
  `ytsteer` prerouting chain;
- the failure counter is reset and the log gets `frontend switch old=<old>
  new=<new>`.

`/usr/bin/ytsteer frontend` runs one check by hand. `ytsteer remove` strips
the marked block from `/etc/dnsmasq.conf`; `uninstall` also removes the state
file. The old `/etc/nftables.d/90-ytui-quic.nft` and `fw4` chain `ytui_quic`
were removed because `ytui_pin` now handles QUIC rejection in the `ytsteer`
table.

Automated test on 2026-12-19 (service stopped, state and config pushed to
`192.0.2.1`): first `ytsteer frontend` stayed on the dead address and wrote
`fails=1`; second rotated to `74.125.205.198`, rewrote the marked block,
restarted dnsmasq and resolved `www.youtube.com` to the new address; a third
run left state and config unchanged; dnsmasq stayed running. From the PC
after rotation: `getent hosts www.youtube.com` returns `74.125.205.198`,
`www.youtube.com` is 200 in 0.25 s, `youtubei.googleapis.com` is 405,
`music.youtube.com` is 200, and HTTP/3 to the pinned address fails in 9 ms.

## Diagnosing the next one

The symptom to recognise is an application that works while one class of its
content is silently missing. Three commands separate the causes:

```sh
dig +short @192.168.1.1 <host>            # DNS answers, or the blocklist ate it
nc -z <ip> 443                            # TCP opens even when TLS will hang
openssl s_client -connect <ip>:443 -servername <host> </dev/null
```

If the third hangs while the second succeeds, it is SNI filtering. Then check
whether the name, or any suffix of it, is in
`/opt/zapret/ipset/zapret-hosts-user-exclude.txt`.
