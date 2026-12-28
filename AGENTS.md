# AGENTS.md

This repository manages OpenWrt router networking files, primarily the murmur proxy configuration, rule generation, and helper scripts.

## Project Map

murmur is the router's proxy. It replaced mihomo on 2026-11-03 and took over the
same ports (DNS `12344`, tproxy `12342`), so nftables and dnsmasq are unchanged.
mihomo was removed from the router and from this repository; its files remain in git
history only.

- `murmur/config.yaml` -> router `/etc/murmur/config.yaml`
- `murmur/init.d` -> router `/etc/init.d/murmur`
- `murmur/config` -> router `/etc/config/murmur`
- `pbr` -> router `/etc/init.d/pbr`
- `proxy-ctl.sh` -> router `/root/proxy-ctl.sh`
- `ytsteer.sh` -> router `/usr/bin/ytsteer`
- `ytsteer.sh install` copies the script to `/usr/bin/ytsteer`, installs router `/etc/init.d/ytsteer` and the dnsmasq `nftset=` lines
- `shell.nix` -> local dev shell for validation and config deploy helpers
- `fetch-murmur.sh` -> downloads the release binary, compresses it for flash with xz, and prints the checksum
- `REFERENCE_MAP.md` -> repo-to-router mapping and external source URLs
- `ARCHITECTURE.md` -> DNS, fake-IP, TPROXY, routing, and binary storage design

## Project Skills

Use these project-local skills when their domain matches the task:

### `murmur-config-review`

Use for any work involving `murmur/config.yaml`, including proxy providers, proxy groups, rule providers, DNS fake-IP, health checks, and routing behavior.

Expected workflow:

1. Read the relevant config section.
2. Check references between providers, groups, rules, and fake-IP filters.
3. Validate locally with:

   ```sh
   nix-shell --run 'yq "." murmur/config.yaml >/dev/null'
   ```

4. Report any reference that points at a provider, group or rule file that does not exist.

### `murmur-docs`

Use for questions about murmur behavior or syntax: `url-test`, `fallback`, `proxy-providers`, `rule-providers`, DNS `fake-ip`, health checks, `expected-status`, `lazy`, `timeout`, `tolerance`, and related settings.

Expected workflow:

1. Query current murmur documentation first.
2. Read the relevant local config section.
3. Explain both the general behavior and the concrete effect in this repo.

### `router-deploy`

Use for router-facing operations: SCP, SSH, copying config, replacing the murmur binary, restarting services, or checking router status/logs.

Safety rules:

- Validate locally before any deploy.
- Confirm live router writes/restarts unless the current user message explicitly includes the exact deploy action and target.
- Never use `/tmp/murmur.d` as a temporary binary path; it is the runtime directory.
- The rule lists live in `/tmp/murmur.d/rules` on purpose: they are refetched weekly and must not cost a flash erase cycle. The proxy watches them and reloads them on change, so a pbr run does not need a restart.
- The current `/usr/bin/murmur` is 26.3 MB and reports `murmur 1.10.0` with `Protocol set: full` (`with_low_memory`, `no_tailscale`, `no_zerotier`, `no_easytier`, `with_gvisor`). It supports `masque`, which `WARP-DE` needs. The router overlay is 84.9 MiB with about 31.7 MiB free as of 2026-12-29; check `df -h /overlay` before replacing `/usr/bin/murmur`.
- Verify a replacement binary with `/usr/bin/murmur -v` and `/usr/bin/murmur -t -d /tmp/murmur.d -f /etc/murmur/config.yaml`. The init script does not pin a SHA-256.

Useful commands:

```sh
nix-shell --run 'murmur-yaml-check'
nix-shell --run 'murmur-deploy-config router:/etc/murmur/config.yaml'
nix-shell --run 'murmur-fetch-router linux-arm64 /tmp --pack'
ssh router '/root/proxy-ctl.sh check'
```

## Current Routing Intent

Verified against router state on 2026-12-29. No `awg*` interfaces are configured:
`/etc/config/network` has no AmneziaWG sections, `awg show` is empty,
`/etc/config/murmur` binds `ifaces 'wan'`, and `/usr/bin/murmur` runs
`murmur 1.10.0` with the full protocol set. The AmneziaWG packages
(`kmod-amneziawg`, `amneziawg-tools`, `luci-proto-amneziawg`) remain installed
but unused.

- Host `192.168.1.3` (`pc`) is forced into murmur by the router-only nftables chain `pc_warp` in `/etc/nftables.d/80-pc-warp.nft`: all external TCP/UDP is marked `0x1` and TPROXY-redirected to `:12342`. In murmur the first rule, `SRC-IP-CIDR,192.168.1.3/32,PC-192.168.1.3`, sends it to the `PC-192.168.1.3` `select` group (`PASS`, `DIRECT`, `WARP-DE`, `VPN`; `WARP-DE` selected in the 2026-12-29 logs). The nft file is not tracked in this repo and not in `/etc/sysupgrade.conf`.
- `RULE-SET,vpn` routes to `VPN`, a `fallback` group whose only rung is `VPN-ALL-AUTO` (`https://platform.claude.com/` probe every 60 s, `expected-status: 200-399`). `VPN-ALL-AUTO` is a `url-test` group over proxy-provider `stable` (probe `https://browser.yandex.ru/generate_204`, 60 s, `timeout: 1000`, `tolerance: 150`); `empty-fallback: REJECT` remains the killswitch.
- `RULE-SET,warp` routes to `WARP`, a `fallback` group over `WARP-DE` then `VPN`. `WARP-DE` is a Cloudflare MASQUE proxy to `162.159.198.2:443` whose `dialer-proxy` is `VPN-DE`, a `url-test` group over `stable` filtered to `GEO:DE.*bunker-k0ta-13-2`. `WARP` probes `http://captive.apple.com/` with `timeout: 12000`.
- Telegram is no longer routed through `warp` or an `awg` tunnel: `pbr` writes `Services/telegram.lst` to `telegram.txt` and `Subnets/IPv4/telegram.lst` to `telegram_ip.txt`; murmur rules send both `telegram` and `telegram_ip` to `VPN`. `tproxy_ip4` still contains the Telegram DC ranges and the `warp_ip` ranges (Viber, `custom-ip-warp.txt`), so native-app connections straight to DC IPs enter TPROXY and match `telegram_ip`. Direct WAN to Telegram remains ISP-blocked. No `tg-ws-proxy` process is running.
- `googlevideo` flows are SNAT-steered to source ports with `bit2 == C` by `table inet ytsteer`; nfqws2 desync stays required; rollback `/usr/bin/ytsteer remove`.
- `MATCH,DIRECT` remains the final rule.

## Verification Expectations

For config changes, run:

```sh
nix-shell --run 'murmur-yaml-check'
```

For shell script changes, run ShellCheck when available:

```sh
nix-shell -p shellcheck --run 'shellcheck fetch-murmur.sh proxy-ctl.sh pbr'
```

For Nix changes, run:

```sh
nix-instantiate --parse shell.nix
```

If an LSP server is unavailable, explicitly report that limitation.

## Router Safety

Router commands may affect live networking. Prefer read-only checks unless deploy/restart is explicitly requested. Always report whether a command was local-only or touched the router.
