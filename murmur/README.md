# murmur router files

Router-side files for the murmur proxy on OpenWrt:

| file | router path | purpose |
| --- | --- | --- |
| `config.yaml` | `/etc/murmur/config.yaml` | Sanitized snapshot of the active proxy config |
| `config` | `/etc/config/murmur` | UCI service settings (`wan` network binding) |
| `init.d` | `/etc/init.d/murmur` | procd service wrapper (`START=98`) |

## Active routing (2026-12-30)

- **PC host `192.168.1.3`**: forced into murmur by the router-only nftables chain
  `pc_warp` (`/etc/nftables.d/80-pc-warp.nft`). The first rule sends it to the
  `PC-192.168.1.3` `select` group (`PASS`, `WARP`, `DIRECT`, `WARP-DE`, `VPN`).
  `/usr/bin/pc-warp-follow` toggles the group and nft set; its default `on`
  target is `WARP`. At the 2026-12-30 check `pc-warp-follow status` reported
  `selector=WARP set=yes`.
- **`warp` domains**: `WARP` fallback over `WARP-DE` then `VPN`.
  `WARP-DE` is a Cloudflare MASQUE proxy to `162.159.198.2:443`, dialled
  through the `VPN-DE` group (`GEO:DE.*rkp-channel-715-017`) over `network: h2`.
  The `WARP` probe is `https://example.com/` every 60 s (`expected-status: 200`,
  `timeout: 12000`, `lazy: false`).
- **`vpn` / Telegram domains**: `VPN` fallback whose only rung is
  `VPN-ALL-AUTO` over the `stable` proxy provider. Both the provider health check
  and `VPN` / `VPN-ALL-AUTO` probes use
  `http://cp.cloudflare.com/generate_204` (`expected-status: 204`).
- **`MATCH`**: `DIRECT`; `ru.byesu.com` is an explicit `DIRECT` exception before
  the `vpn` rule.

No `awg*` interfaces are configured; `/etc/config/murmur` binds `ifaces 'wan'`.
The AmneziaWG packages remain installed but unused.

## Secrets

`WARP-DE` registration key material is intentionally not published here.
`config.yaml` keeps `<warp-private-key>` and `<warp-public-key>` placeholders;
copy the live key pair from the router's `/etc/murmur/config.yaml` before
deploying this snapshot. The router's active file is the source of truth for the
keys.

This sanitized snapshot is **not directly deployable**: `murmur -t` /
`murmur-validate` will reject the placeholder keys. Do not `wget` or `scp` this
file over the router's `/etc/murmur/config.yaml` without restoring both keys
first, and do not overwrite a live config that has them.

## Operational note

`VPN-DE` matches provider nodes by name, so the filter becomes stale when the
`stable` subscription rotates. On 2026-12-30 the filter matched no current node:
`VPN-DE` resolved to `REJECT`, `WARP-DE` was marked not alive, and `WARP`
fell back to `VPN`. Verify and update the filter when restoring the direct
MASQUE path.

## Validation

```sh
nix-shell --run 'murmur-yaml-check'
```

The root repository docs (`AGENTS.md`, `ARCHITECTURE.md`, `MURMUR_INSTALL.md`,
`REFERENCE_MAP.md`) have additional router context; keep their routing notes in
sync when changing this directory.
