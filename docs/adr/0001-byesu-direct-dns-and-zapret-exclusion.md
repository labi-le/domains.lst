# 0001: Route byesu.com through VPN

## Status

Accepted.

## Context

The provider's `byesu.com` infrastructure is split across two addresses.

`57.129.54.222` serves a valid `byesu.com` certificate, but large TLS
responses from that path stall after roughly 16 KB. Small API responses and
the `/wallet` HTML work; the 333 KB and multi-megabyte web UI assets do not.
The stall reproduces with `nfqws2` stopped, so zapret desync is not the cause.

`82.25.174.53` serves the web UI and assets completely, but its certificate
contains only `ru.byesu.com`. TLS with SNI `byesu.com` or `docs.byesu.com` to
that address ends with an unexpected EOF.

`api.byesu.com` is hosted on Cloudflare. Keeping `byesu.com` in the direct
path did not make the web UI usable: the old `/etc/hosts` override to
`82.25.174.53` broke apex TLS after the certificate changed, and public DNS
points the apex to the throttled `57.129.54.222` path.

## Decision

1. Add `byesu.com` to `custom-set.txt`, which routes `+.byesu.com` through the
   `vpn` rule set in murmur. DNS returns fake-IP addresses in `198.18.1.0/24`
   and TLS connections leave through the selected VPN node.
2. Keep `ru.byesu.com` direct despite the wildcard: add
   `DOMAIN,ru.byesu.com,real-ip` to `dns.fake-ip-filter` before
   `RULE-SET,vpn,fake-ip`, and add `DOMAIN,ru.byesu.com,DIRECT` to `rules`
   before `RULE-SET,vpn,VPN`.
3. Do not pin `byesu.com`, `www.byesu.com` or `docs.byesu.com` in the router
   `/etc/hosts`.
4. Keep `byesu.com` excluded from zapret desync in
   `/etc/nfqws2/lists/exclude.list`; the route through VPN does not depend on
   zapret.

## Alternatives

- Use `https://ru.byesu.com/wallet` and `https://ru.byesu.com/v1`. This works
  without VPN, but does not restore the requested `byesu.com` URL.
- Pin the apex to `82.25.174.53` in `/etc/hosts`. Rejected because that
  server's certificate does not cover `byesu.com`.
- Pin the apex to `57.129.54.222` in `/etc/hosts`. It restores only small
  responses; large assets still stall.
- Ask the provider to serve `byesu.com` and `docs.byesu.com` on
  `82.25.174.53` or fix the `57.129.54.222` transfer stall. Still the clean
  long-term fix; the VPN route is the router-side workaround.

## Consequences

- `https://byesu.com/wallet`, its JavaScript and CSS assets, and the API work
  through the VPN. Verified: HTML 3211 bytes, vendor JS 332810 bytes, CSS
  448549 bytes, API responds 401 without a token as expected.
- `ru.byesu.com` resolves to the real direct address `82.25.174.53` and is
  routed `DIRECT`; its wallet and API were verified working without VPN.
- `api.byesu.com` remains in the `+.byesu.com` wildcard and routes through
  VPN; it was verified working via fake-IP.
- Clients holding a cached direct `57.129.54.222` answer must wait for DNS TTL
  expiry or reload DNS before the web UI uses the VPN route.
- The VPN dependency stays until the provider fixes TLS on
  `82.25.174.53` or the large-transfer path on `57.129.54.222`.
