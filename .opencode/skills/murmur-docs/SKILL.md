---
name: murmur-docs
description: Use for questions about murmur behavior, including proxy-groups, url-test, fallback, proxy-providers, DNS fake-ip, rule-providers, health checks, expected-status, lazy, tolerance, dialer-proxy, masque, and config syntax.
---

# Murmur Docs

Use this skill when the user asks how murmur works or what a murmur config
setting means.

## Required Documentation Flow

1. Query current murmur documentation first. Upstream docs/README live at
   `https://github.com/labi-le/murmur` (docs under `docs/`), or cite local docs
   in this repo.
2. Read the relevant section of `murmur/config.yaml` and, for live behavior,
   inspect the router `/etc/murmur/config.yaml` read-only (avoid printing keys).
3. Answer in two layers:
   - What murmur documentation says generally.
   - What that means in this router's current configuration.

## Common Topics

Use this skill for these topics:

- `url-test` and `fallback` selection, health checks and `tolerance`.
- `proxy-providers`, provider `health-check`, and `exclude-type`.
- `rule-providers` / `RULE-SET` routing.
- `fake-ip`, `fake-ip-filter`, `real-ip`, and domain restoration.
- `expected-status`, `timeout`, `lazy`, `max-failed-times`, `empty-fallback`.
- `type: masque` and `dialer-proxy`.

## Current Router Context

- No `awg*` interfaces are configured (2026-12-29); do not explain current
  behavior in terms of `awg0`, `awg1`, `awg2`, or `WARP-AWG*`.
- `WARP-DE` is a `type: masque` proxy to `162.159.198.2:443`, dialed through
  `dialer-proxy: VPN-DE` (a `url-test` over `stable` filtered to
  `GEO:DE.*bunker-k0ta-13-2`).
- `WARP` is a `fallback` over `WARP-DE` then `VPN`, probing
  `http://captive.apple.com/` with `timeout: 12000`, `lazy: false`.
- `VPN` is a `fallback` whose only rung is `VPN-ALL-AUTO`, probing
  `https://platform.claude.com/` with `expected-status: 200-399`.
- `VPN-ALL-AUTO` is a `url-test` over `stable`, probing
  `https://browser.yandex.ru/generate_204` (`timeout: 1000`, `tolerance: 150`,
  `expected-status: 204`, `max-failed-times: 1`, `empty-fallback: REJECT`).
- `PC-192.168.1.3` is a `select` group (`PASS`, `DIRECT`, `WARP-DE`, `VPN`);
  host `192.168.1.3` is force-TPROXIED by `/etc/nftables.d/80-pc-warp.nft`.
- Telegram rules go to `VPN` via `telegram` and `telegram_ip` rule sets.
- DNS fake-IP is `198.18.1.0/24`; `.lan` / `.local`, `realip`, and
  `ru.byesu.com` are `real-ip`, while `vpn`, `telegram`, `warp` sets are
  `fake-ip`.

## Answer Style

- Speak in the user's language.
- Link local files when mentioning them, for example `murmur/config.yaml` or
  `ARCHITECTURE.md`.
- If documentation and observed config could be interpreted differently, say so
  and identify what would need runtime verification.

## Boundaries

- Do not edit files unless the current user message explicitly asks to implement/change/fix something.
- Do not deploy or restart router services. Use `router-deploy` for that.
