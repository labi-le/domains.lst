---
name: zapret-exclude
description: Use when a domain must be excluded from zapret's DPI desync, or when a client says a site is reachable but something (audio, video, an API call) silently fails. Covers editing zapret-exclude-ensure.lst, applying it on the router, and deciding whether an exclusion is the right lever at all.
---

# Zapret Exclude Entry

The router currently runs zapret2 (`nfqws2-keenetic`) with config
`/etc/nfqws2/nfqws2.conf`. Its exclude list is
`/etc/nfqws2/lists/exclude.list`, passed to nfqws2 as
`--hostlist-exclude=/etc/nfqws2/lists/exclude.list`.

The old zapret v1 install (`/opt/zapret`, `/opt/zapret/ipset/zapret-hosts-user-exclude.txt`,
`/etc/init.d/zapret`) is retired and `/opt` does not exist on the current
OpenWrt 25.12.7 router. The repo's `zapret-exclude-ensure.sh` still points at those
old paths, so it is not applicable to the current router as written; do not run
it expecting an effect. `zapret-exclude-ensure.lst` remains the tracked record of
exclusions and should stay in sync with the router list.

An entry is wrong in either direction and both failures are silent:

- A name that is in the list but needs the bypass: TLS handshake hangs to
  timeout, because the ISP's SNI filter has nothing to fight.
- A name that is not in the list but cannot survive desync: an instant
  `WRONG_VERSION_NUMBER` or `SSLV3_ALERT_HANDSHAKE_FAILURE`, because the
  mangled ClientHello hits a server that answers in plaintext or with a fatal
  alert.

## Decide the lever first

Before adding an entry, classify the failure on a client behind the router, not
on the router itself:

```sh
dig +short @192.168.1.1 <host>        # DNS answers, or the blocklist ate it
nc -z <ip> 443                        # TCP opens even when TLS will hang
openssl s_client -connect <ip>:443 -servername <host> </dev/null
```

- Hangs only for one SNI, from every address: ISP SNI filter. The name should
  **not** be excluded — it needs the bypass.
- Instant alert, plaintext reply, or a TLS **protocol** error such as
  `UNSOLICITED_EXTENSION`, `INVALID_SESSION_ID` or a connection reset, for every
  SNI including `example.com`: not a filter, a server that desync breaks. The
  name should be excluded.
- Alternating between addresses across repeated probes: edge flakiness, not a
  config defect. No list entry fixes it.
- Timeout **in both states** — with desync applied and with the name excluded:
  the entry buys nothing at all, because the address is unreachable rather than
  mangled. Drop it and use the routing lever (the foreign VPN list) instead;
  keeping it in the exclude list only denies the name the bypass if the filter
  ever becomes the cause.

Re-probe after the entry lands, and probe more than once: on these paths a
single result in either direction is noise. `CERTIFICATE_VERIFY_FAILED` after
the change is a **success** — the handshake completed and only the leaf does not
cover the probed hostname.

The Alipay measurement in `dpi-bypass.md` is the worked example of all four.

## Edit the entry

Entries in `zapret-exclude-ensure.lst` stay one per line as the record:

- `+name` keep present and active in the router's list.
- `-name` comment out an active line (`cloudfront.net` is the current one, so
  the Duolingo web CDNs get the bypass the ISP denies them).

```sh
cd ~/PhpstormProjects/domains.lst
printf '+%s\n' 'example.com' >> zapret-exclude-ensure.lst
```

Commit and push the change. Check for an existing entry before adding: the
shipped list already carries names such as `stepfun.ai`, and a duplicate in the
ensure list is a no-op that reads like a fix.

## Apply

On the current router the exclude list is `/etc/nfqws2/lists/exclude.list`.
There is no working on-router ensure script yet; either update
`zapret-exclude-ensure.sh` for the nfqws2 paths or apply the entry manually over
SSH, keeping the repo list in sync:

- add a bare domain line for `+name`;
- comment out the line for `-name`;
- reload/restart `/etc/init.d/nfqws2-keenetic` after the edit.

Do not hand-edit `/opt/zapret/ipset/zapret-hosts-user-exclude.txt`: that v1 path
does not exist on the current router.

## Verify

```sh
ssh router 'grep -n "example" /etc/nfqws2/lists/exclude.list'
ssh router 'logread | grep -i nfqws2 | tail'
```

Then re-run the three probes above from a client behind the router. The router's
own `openssl s_client` is not a usable probe; measure from the client.
