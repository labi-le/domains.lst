---
name: murmur-config-review
description: Use when reviewing, explaining, or changing this repo's murmur configuration, especially murmur/config.yaml, proxy-providers, proxy-groups, DNS fake-ip settings, rule-providers, health checks, and routing behavior.
---

# Murmur Config Review

Use this skill for any task that touches or evaluates `murmur/config.yaml` or the
router's active `/etc/murmur/config.yaml`.

## Scope

Important repo files:

- `murmur/config.yaml` - murmur static config snapshot. The active router config
  (2026-12-29) differs: it uses `WARP-DE` (MASQUE), `VPN-DE`, and the
  `PC-192.168.1.3` select group, with no `awg` proxies. It also contains MASQUE
  key material, so never paste or commit that secret.
- `murmur/init.d` - procd init script deployed to `/etc/init.d/murmur`.
- `murmur/config` - UCI service settings; the router currently sets `ifaces 'wan'`.
- `shell.nix` - `murmur-yaml-check`, `murmur-deploy-config`, `murmur-deploy`,
  `murmur-fetch-router`.
- `MURMUR_INSTALL.md` - operational install, validation, deploy, verification.
- `REFERENCE_MAP.md` - repo-to-router mapping and external sources.
- `ARCHITECTURE.md` - DNS, fake-IP, TPROXY, routing and storage design.

No `awg*` interfaces are configured on the router as of 2026-12-29: `awg show` is
empty and `/etc/config/network` has no AmneziaWG sections. The AmneziaWG packages
remain installed but unused. Do not add `awg` proxies unless the user explicitly
asks for a new tunnel.

Current intended routing on the router (`/etc/murmur/config.yaml`, 2026-12-29):

1. Host `192.168.1.3` is forced into TPROXY by the router-only nft chain `pc_warp`
   in `/etc/nftables.d/80-pc-warp.nft`. Murmur rule
   `SRC-IP-CIDR,192.168.1.3/32,PC-192.168.1.3` sends it to the
   `PC-192.168.1.3` select group (`PASS`, `DIRECT`, `WARP-DE`, `VPN`; observed
   selection `WARP-DE`). That nft file is not tracked in this repo and not in
   `/etc/sysupgrade.conf`.
2. `RULE-SET,vpn` routes to `VPN`, a `fallback` group whose only rung is
   `VPN-ALL-AUTO`. `VPN` probes `https://platform.claude.com/` every 60 s
   (`expected-status: 200-399`, `lazy: false`).
3. `VPN-ALL-AUTO` is a `url-test` group over proxy-provider `stable`. It probes
   `https://browser.yandex.ru/generate_204` every 60 s with `timeout: 1000`,
   `tolerance: 150`, `expected-status: 204`, `max-failed-times: 1`, `lazy: false`.
   `empty-fallback: REJECT` is the killswitch: the default fallback would egress
   VPN domains straight to the WAN.
4. `stable` is served by the sub-preprocessor at
   `http://192.168.1.2:7008/stable.txt`, interval 3600, health check
   `http://cp.cloudflare.com/generate_204` (60 s, timeout 1000, expected 204,
   `lazy: false`). `exclude-type` drops unwanted subscription node types
   including `masque`; the explicit `WARP-DE` proxy is the only masque path.
5. `RULE-SET,warp` routes to `WARP`, a `fallback` over `WARP-DE` then `VPN`.
   `WARP-DE` is a Cloudflare MASQUE proxy to `162.159.198.2:443` whose
   `dialer-proxy` is `VPN-DE`, a `url-test` over `stable` filtered to
   `GEO:DE.*bunker-k0ta-13-2` (same probe/timeout/tolerance as `VPN-ALL-AUTO`,
   `empty-fallback: REJECT`). If `VPN-DE` has no node, `WARP-DE` cannot dial and
   `WARP` falls through to `VPN`.
6. `WARP` probes `http://captive.apple.com/` every 300 s with `lazy: false`,
   `timeout: 12000`, `expected-status: 200`. The off-net probe matters because
   Cloudflare is reachable even when WARP egress is broken.
7. Telegram routes to `VPN`, not `WARP`: `RULE-SET,telegram,VPN` and
   `RULE-SET,telegram_ip,VPN,no-resolve`, with `RULE-SET,telegram,fake-ip` in
   `dns.fake-ip-filter`. `pbr` writes `Services/telegram.lst` to `telegram.txt`
   and `Subnets/IPv4/telegram.lst` to `telegram_ip.txt`; `tproxy_ip4` aggregates
   `telegram_ip.txt` and `warp_ip.txt` (Viber plus `custom-ip-warp.txt`).
8. `DOMAIN,ru.byesu.com,real-ip` and `DOMAIN,ru.byesu.com,DIRECT` keep
   `ru.byesu.com` direct while apex `byesu.com` stays in `vpn`.

## Review Checklist

When reviewing or editing config, check all of these:

- `proxy-groups[].use` entries reference existing `proxy-providers`.
- `proxy-groups[].proxies` entries reference existing proxies, groups, or known
  built-ins (`DIRECT`, `REJECT`, and `PASS` as used by the PC select group).
- `rules` and `dns.fake-ip-filter` `RULE-SET` entries reference existing
  `rule-providers`.
- `rule-providers` paths match `/tmp/murmur.d/rules/*.txt`; `proxy-providers`
  paths match `/tmp/murmur.d/providers/*.yaml`.
- `WARP-DE.dialer-proxy` points at an existing group (`VPN-DE`), and that group
  can actually select a node from `stable`.
- Health checks have intentional `url`, `interval`, `timeout`, `lazy`,
  `expected-status`, and `max-failed-times` values.
- `WARP` keeps `WARP-DE` before `VPN`, the off-net probe and the 12000 ms timeout.
- Telegram and `telegram_ip` rules stay above the `warp` rules and `telegram` stays
  in `dns.fake-ip-filter`.
- `empty-fallback: REJECT` stays on `VPN-ALL-AUTO` and `VPN-DE`.
- `PC-192.168.1.3` keeps its `select` group and the `SRC-IP-CIDR` rule stays first.
- `.lan` / `.local` stay `real-ip`; `MATCH,DIRECT` stays the final rule.

## Validation

After any config edit, run:

```sh
nix-shell --run 'murmur-yaml-check'
```

Local `murmur` binary may be unavailable outside the router. When validating on
the router, use:

```sh
ssh router '/usr/bin/murmur -t -d /tmp/murmur.d -f /etc/murmur/config.yaml'
```

## Safety Rules

- Do not deploy to the router from this skill. Use `router-deploy`.
- Do not overwrite `/etc/murmur/config.yaml` with the stale repo snapshot; the
  active router config contains WARP-DE MASQUE keys and differs from the repo.
- Do not change rule lists, generated runtime files, or router state unless the
  user explicitly asks.
- Do not use `/tmp/murmur.d` as a temporary binary path; it is the runtime
  directory.
