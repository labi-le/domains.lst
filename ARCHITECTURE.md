# Architecture

## Overview

- `dnsmasq` remains the LAN-facing resolver on port `53` and keeps DHCP, `.lan` records, and explicit domain overrides.
- `murmur` owns external fake-IP handling, transparent proxy interception, proxy-provider selection, and outbound routing policy. It replaced `mihomo` on 2026-11-03.
- `stubby` remains the local upstream DNS resolver used by `murmur`.

## Traffic Flow

### DNS

1. LAN client sends DNS query to `dnsmasq` on `:53`.
2. Local `.lan` names and static dnsmasq rules are answered by `dnsmasq` itself.
3. Generic upstream DNS is forwarded by `dnsmasq` to `murmur` on `127.0.0.1:12344`.
4. `murmur` resolves upstream names through `stubby` on `127.0.0.1:5453`.
5. For external domains in fake-IP flow, `murmur` returns an address from `198.18.1.0/24`.
6. `network.loopback` carries `198.18.1.1/24`, so router-originated traffic to a fake-IP address stays local instead of leaving via the WAN. `pbr` warns when `lo` does not cover the configured `fake-ip-range`.

The DNS listener opens before the rule-providers finish loading, so the first queries
are answered by `MATCH,real-ip`. `dnsmasq` then pins that real address for the
whole upstream TTL, and for those minutes the domain never reaches the proxy at
all. The init script therefore flushes the `dnsmasq` cache twice after startup:
once as soon as the DNS port answers, and once more a few seconds later.

### Transparent Proxy

1. Client connects to a fake-IP address from `198.18.1.0/24`, or to a destination in the `tproxy_ip4` set.
2. `nftables` marks and TPROXY-redirects that traffic to `murmur` on `:12342`.
   - `prerouting_tproxy` in `/etc/nftables.d/99-tproxy.nft` handles the fake-IP subnet and `tproxy_ip4` destinations for `br-lan`.
   - Host `192.168.1.3` is additionally forced into `murmur` by the router-only chain `pc_warp` in `/etc/nftables.d/80-pc-warp.nft`: all TCP/UDP from that host except LAN `192.168.1.0/24`, multicast and broadcast is marked `0x1` and TPROXY-redirected to `:12342`. The file is not tracked in this repository and is not listed in `/etc/sysupgrade.conf`.
3. `murmur` restores the original domain from its fake-IP mapping.
4. `murmur` applies routing rules and selects the outbound path.

### Outbound Paths

No `awg*` interfaces are configured on the router. Verified on 2026-12-29:
`awg show` is empty, `/etc/config/network` has no AmneziaWG sections, and
`/etc/config/murmur` binds only `ifaces 'wan'`. The AmneziaWG packages
(`kmod-amneziawg`, `amneziawg-tools`, `luci-proto-amneziawg`) remain installed
but are unused.

The outbound paths are murmur's own proxies:

- `WARP-FOREIGN`: a Cloudflare MASQUE proxy (`162.159.198.2:443`) with `network: h3-l4proxy`, `udp: true`, `initial-mtu: 1400`, automatic `mtu`, `l4-connections: 8`, `congestion-controller: cubic` and `handshake-via: socks5h://FI@192.168.1.2:1081`. The helper carries only the QUIC handshake and migration; TCP uses pooled HTTP/3 L4 streams, UDP/QUIC uses the CONNECT-IP TUN fallback, and payload goes direct with the Finland exit after migration.
- `psiphon-proxy` helper: `psiphon-gateway` on the LAN host at `192.168.1.2:1081` selects the region from the SOCKS5 username, caches the Psiphon `AvailableEgressRegions` list, and keeps at most four per-region processes with LRU eviction. It is needed for handshakes and reconnects only.
- `VPN-ALL-AUTO`: a `url-test` group over the `stable` proxy-provider.
- `DIRECT` and `PASS`: raw WAN and bypass.

## Routing

### Host 192.168.1.3

- The managed rule `SRC-IP-CIDR,192.168.1.3/32,PC` sends this host's traffic to the `PC` `select` group.
- The group options are `PASS`, `WARP`, `DIRECT`, `WARP-FOREIGN` and `VPN`; `NOTEBOOK` has the same options. `/usr/bin/pc-warp-follow` rewrites the managed rule and toggles the selector.
- Because the `pc_warp` chain force-TPROXIES every external TCP/UDP flow from the host, all of this traffic enters murmur even when the group selection is `DIRECT` or `PASS`.

### VPN Path

- `RULE-SET,vpn` routes to `VPN`.
- `VPN` is a `fallback` group whose only rung is `VPN-ALL-AUTO`. Both probes use `http://cp.cloudflare.com/generate_204` every 60 s with `expected-status: 204` and `lazy: false`; a vendor-specific probe could mark every provider node dead while ordinary traffic still worked.
- `VPN-ALL-AUTO` is a `url-test` group over proxy-provider `stable` (`timeout: 1000`, `tolerance: 150`, `max-failed-times: 1`, `lazy: false`).
- The `stable` provider is a pre-filtered list served by the sub-preprocessor on the LAN host (`http://192.168.1.2:7008/stable.txt`). Its own health check probes `http://cp.cloudflare.com/generate_204` every 60 s with `expected-status: 204`. `exclude-type` drops subscription node types the router does not want to dial, including `masque`.
- An empty `stable` provider must not degrade to `COMPATIBLE`, which would egress the VPN domains straight to the WAN, so `empty-fallback` is `REJECT`.

### WARP Path

- `RULE-SET,warp` routes to `WARP`.
- `WARP` is a `fallback` group over `VPN` only. Its probe is `https://example.com/` with `timeout: 12000`, `expected-status: 200` and `lazy: false`.
- `WARP-FOREIGN` is a separate MASQUE proxy in the `PC` and `NOTEBOOK` selectors. It runs the hybrid path: pooled HTTP/3 L4 streams for TCP and a CONNECT-IP TUN stack for UDP/QUIC. The handshake goes through `psiphon-proxy` with explicit Finland region `socks5h://FI@192.168.1.2:1081`; payload goes direct after QUIC migration and keeps `loc=FI`.
- The helper gateway at `192.168.1.2:1081` caches `AvailableEgressRegions` and evicts the least recently used region process above four active processes. Current available regions include `FI`, `LT`, `PL`, `DE` and other European/US codes; `EE`, `LV` and CIS codes are absent and fail fast once the list is cached.

### Telegram

- `pbr` writes `Services/telegram.lst` to `telegram.txt` (domains) and `Subnets/IPv4/telegram.lst` to `telegram_ip.txt` (IPv4 CIDRs).
- Murmur sends both `RULE-SET,telegram` and `RULE-SET,telegram_ip` to `VPN`, and `telegram` is in `dns.fake-ip-filter` as `fake-ip`.
- The aggregated `tproxy_ip4` nft set contains both the Telegram DC ranges (`telegram_ip.txt`) and the `warp_ip` ranges (Viber plus `custom-ip-warp.txt`), so native-app connections straight to DC IPs enter the proxy through TPROXY. Inside murmur they match `RULE-SET,telegram_ip,VPN,no-resolve` and leave via `VPN`.
- Direct WAN to Telegram's DC ranges remains blocked by the ISP, so a tunnel is required. Telegram is not pinned in `hosts`. No `tg-ws-proxy` process was running on the router at the 2026-12-29 check.

### Direct Path

- `MATCH,DIRECT` handles everything not matched by the `vpn`, `telegram`, or `warp` rules, and `DOMAIN,ru.byesu.com,DIRECT` precedes the `vpn` rule as an explicit direct exception.

## Storage

Two kinds of state, kept apart on purpose:

**On flash (survives a reboot, written rarely):**

- `/usr/bin/murmur`: the binary, a normal executable
- `/etc/murmur/config.yaml`, `/etc/init.d/murmur`, `/etc/config/murmur`
- `/etc/nftables.d/99-tproxy.nft`: the TPROXY rules, rendered by pbr
- `/etc/nftables.d/80-pc-warp.nft`: the router-only `pc_warp` chain for `192.168.1.3` (not tracked in this repository and not in `/etc/sysupgrade.conf`)

**In tmpfs (wiped on reboot, written often):**

- `/tmp/murmur.d/rules/*.txt`: the rule lists, refetched by pbr
- `/tmp/murmur.d/providers/*.yaml`: the proxy-provider cache
- `/tmp/murmur.d/cache.db`

The rule lists change weekly and grow to tens of kilobytes; writing them to flash
every week costs erase cycles for no benefit. They live in tmpfs and are refetched.

The binary has to be present before the network is up, so it lives on flash like any
other package. The current router binary is `murmur 1.10.0`, 26.3 MB, reporting
`Protocol set: full` with tags `with_low_memory`, `no_tailscale`, `no_zerotier`,
`no_easytier` and `with_gvisor`. It supports `masque`, which `WARP-FOREIGN` requires.
The overlay is 84.9 MiB.

## Static Vs Runtime

### Static

- `/etc/murmur/config.yaml`
- `/etc/init.d/murmur`
- `/etc/config/murmur`
- `/etc/init.d/pbr`
- `/etc/config/dhcp`
- `/etc/config/firewall`
- `/etc/nftables.d/99-tproxy.nft`
- `/etc/nftables.d/80-pc-warp.nft`
- `/usr/bin/murmur`

### Runtime

- `/tmp/murmur.d/cache.db`
- `/tmp/murmur.d/rules/*.txt`
- `/tmp/murmur.d/providers/*.yaml`

## Important Files In This Repository

- `murmur/config.yaml` contains the sanitized current murmur static config (`WARP-FOREIGN`, `PC`/`NOTEBOOK` selectors, `VPN`/`WARP` groups). WARP MASQUE keys are placeholders; live keys stay on the router.
- `murmur/README.md` records the active router routing snapshot and helper details.
- `murmur/init.d` contains the procd init script for `murmur`.
- `murmur/config` contains the UCI service configuration for `murmur`; the router sets `ifaces 'wan'`.
- `psiphon-proxy` is a separate LAN repository (`https://github.com/labi-le/psiphon-proxy`) providing the SOCKS5 helper at `192.168.1.2:1081`.
- `pbr` regenerates the rule files under `/tmp/murmur.d/rules`, rewrites `/etc/nftables.d/99-tproxy.nft` for the current fake-IP subnet, and refreshes the TPROXY IP set.
- `proxy-ctl.sh` is the admin helper for status, health checks, restarts and rule refreshes.
- `fetch-murmur.sh` downloads the compact ARM64 nightly release asset from `Prerelease-Alpha` and prints the checksum.
- `REFERENCE_MAP.md` maps repository files to router paths and lists external sources.
- `OPENWRT_UPGRADE.md` records the current OpenWrt 25.12.7 U-Boot mod layout, upgrade pitfalls and router findings.

## Operational Notes

- `.lan` names must stay with `dnsmasq`; they must not be pushed into fake-IP flow.
- Old `/tmp/dnsmasq.d/00_vpn.conf` and `/tmp/dnsmasq.d/00_warp.conf` must not exist. If they reappear, they bypass `murmur` fake-IP ownership and break reverse mapping.
- Mutable `murmur` runtime data stays under `/tmp/murmur.d`, not `/etc/murmur`, to avoid unnecessary flash writes.
- After a reboot the rule files are empty until pbr has refetched them. pbr runs first (`START=97`) and the proxy second (`START=98`): a proxy started earlier would match nothing and send every proxied domain to `MATCH,DIRECT`. Measured on this router: the gap between the proxy starting and pbr finishing was about 25 seconds.
- murmur watches the rule files and reloads them by itself, so a later pbr run does not need a restart. The log line is `[Provider] <name>'s content update`.
- pbr reads `/etc/murmur/config.yaml` directly. It must not ask which process holds the tproxy port: it runs before the proxy does.
- The temporary binary staging path must not reuse `/tmp/murmur.d`, because that path is the runtime directory.
- `/etc/nftables.d/80-pc-warp.nft` is not kept by sysupgrade; restore it after a firmware upgrade or add it to `/etc/sysupgrade.conf`.
- Flow offload must be delayed past `nfqws2` NFQUEUE windows on OpenWrt 25.12.7. The patched firewall4 template uses `ct original packets ge 128 flow offload @ft`; reapply with `flow-offload-fix.sh` after firewall4/sysupgrade updates, or disable both flow offload options. Without this, `nfqws2` is bypassed early and sites such as `cdn.stencil.so` stall after about 20 KB. See `OPENWRT_UPGRADE.md`.
