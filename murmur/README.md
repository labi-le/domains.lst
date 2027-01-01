# murmur router files

Router-side files for the murmur proxy on OpenWrt:

| file | router path | purpose |
| --- | --- | --- |
| `config.yaml` | `/etc/murmur/config.yaml` | Sanitized snapshot of the active proxy config |
| `config` | `/etc/config/murmur` | UCI service settings (`wan` network binding) |
| `init.d` | `/etc/init.d/murmur` | procd service wrapper (`START=98`) |

## Active routing (2027-01-01)

- **PC host `192.168.1.3`**: forced into murmur by the router-only nftables chain
  `pc_warp` (`/etc/nftables.d/80-pc-warp.nft`). The first rule,
  `SRC-IP-CIDR,192.168.1.3/32,PC`, sends it to the `PC` `select` group (`PASS`,
  `WARP`, `DIRECT`, `WARP-FOREIGN`, `VPN`). `/usr/bin/pc-warp-follow` toggles the
  group and the managed rule; default `on` target is `WARP`.
- **`warp` domains**: `WARP` fallback whose only rung is `VPN`. The `WARP` probe is
  `https://example.com/` every 60 s (`expected-status: 200`, `timeout: 12000`,
  `lazy: false`).
- **`WARP-FOREIGN`**: a Cloudflare MASQUE proxy to `162.159.198.2:443` with
  `network: h3-l4proxy`, `udp: true`, `initial-mtu: 1400`, automatic `mtu`,
  `l4-connections: 8`, `congestion-controller: cubic` and
  `handshake-via: "socks5h://FI@192.168.1.2:1081"`. The helper carries the QUIC
  handshake and migration only; TCP runs over the pooled HTTP/3 L4 connections,
  UDP/QUIC over the CONNECT-IP TUN fallback, and payload then goes direct with a
  Finland exit.
- **`vpn` / Telegram domains**: `VPN` fallback whose only rung is `VPN-ALL-AUTO` over
  the `stable` proxy provider. The provider health check and the `VPN` /
  `VPN-ALL-AUTO` probes use `http://cp.cloudflare.com/generate_204`
  (`expected-status: 204`).
- **`MATCH`**: `DIRECT`; `ru.byesu.com` is an explicit `DIRECT` exception before
  the `vpn` rule.

No `awg*` interfaces are configured; `/etc/config/murmur` binds `ifaces 'wan'`.
The AmneziaWG packages remain installed but unused.

### WARP-FOREIGN helper

The handshake helper is the `psiphon-proxy` gateway on the LAN host at
`192.168.1.2:1081` (`https://github.com/labi-le/psiphon-proxy`). The SOCKS5 username
selects the region; this config uses explicit `FI`. The gateway caches the Psiphon
`AvailableEgressRegions` list and keeps at most four region processes with LRU
eviction. Current regions include `FI`, `LT`, `PL`, `DE` and others from that list;
`EE`, `LV` and CIS codes such as `KZ`, `GE`, `AM`, `AZ`, `MD`, `UA`, `BY` are absent
and rejected immediately once the list is cached.

The helper is needed only for new handshakes and reconnects. Established WARP
payload traffic does not pass through it.

## Secrets

`WARP-FOREIGN` registration key material is intentionally not published here.
`config.yaml` keeps `<warp-private-key>` and `<warp-public-key>` placeholders;
copy the live key pair from the router's `/etc/murmur/config.yaml` before
deploying this snapshot. The router's active file is the source of truth for the
keys.

This sanitized snapshot is **not directly deployable**: `murmur -t` /
`murmur-validate` will reject the placeholder keys. Do not `wget` or `scp` this
file over the router's `/etc/murmur/config.yaml` without restoring both keys
first, and do not overwrite a live config that has them. The dev-shell deploy
helpers also refuse to run while the placeholders are present.

## Validation

```sh
nix-shell --run 'murmur-yaml-check'
```

The root repository docs (`AGENTS.md`, `ARCHITECTURE.md`, `MURMUR_INSTALL.md`,
`REFERENCE_MAP.md`) have additional router context; keep their routing notes in
sync when changing this directory.
