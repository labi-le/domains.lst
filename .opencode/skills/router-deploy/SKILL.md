---
name: router-deploy
description: Use when deploying this repo's murmur/OpenWrt files to the router, copying murmur/config.yaml, updating the murmur binary, restarting router services, or checking router-side status/logs over SSH.
---

# Router Deploy

Use this skill for router-facing operations. Router writes, service restarts and
binary replacement affect a live shared device; handle them carefully.

## Repo To Router Map

- `murmur/config.yaml` -> `/etc/murmur/config.yaml` (review first; the active router
  config differs from the repo snapshot and contains WARP-DE MASQUE keys)
- `murmur/init.d` -> `/etc/init.d/murmur`
- `murmur/config` -> `/etc/config/murmur` (router has `ifaces 'wan'`)
- `pbr` -> `/etc/init.d/pbr`
- `proxy-ctl.sh` -> `/root/proxy-ctl.sh`
- `ytsteer.sh` -> `/usr/bin/ytsteer` (installed by `ytsteer.sh install`)
- `fetch-murmur.sh` / `murmur-fetch-router` download the release binary

Runtime paths on the router:

- `/tmp/murmur.d/cache.db`
- `/tmp/murmur.d/rules/*.txt`
- `/tmp/murmur.d/providers/*.yaml`

Static router files:

- `/etc/murmur/config.yaml`
- `/etc/init.d/murmur`
- `/etc/config/murmur`
- `/etc/nftables.d/99-tproxy.nft` (rendered by pbr)
- `/etc/nftables.d/80-pc-warp.nft` (router-only `pc_warp` chain; not tracked in
  this repo and not in `/etc/sysupgrade.conf`)

Never use `/tmp/murmur.d` as a temporary binary filename; it is the runtime
directory.

## Safety Gate

Before any router write, confirm the target host/path unless the current user
message explicitly includes the exact deploy action and target.

Router writes include:

- `scp` to the router.
- Replacing `/usr/bin/murmur`.
- Restarting or enabling services.
- Writing files under `/etc`, `/usr/bin`, `/tmp` or `/etc/nftables.d` on the router.

Read-only SSH checks are allowed when needed. Do not deploy the tracked
`murmur/config.yaml` over the router without reconciling it against the active
config.

## Config Deploy Workflow

Validate locally first:

```sh
nix-shell --run 'murmur-yaml-check'
```

Deploy config (only after reviewing the active router file):

```sh
nix-shell --run 'murmur-deploy-config router:/etc/murmur/config.yaml'
```

Router-side validation after deploy:

```sh
ssh router '/usr/bin/murmur -t -d /tmp/murmur.d -f /etc/murmur/config.yaml'
```

Restart only when explicitly requested/confirmed:

```sh
ssh router '/etc/init.d/murmur restart'
```

## Binary Update Workflow

Check overlay space first; the current binary is 26.3 MB and the overlay has about
31.7 MiB free (2026-12-29):

```sh
ssh router 'df -h /overlay'
nix-shell --run 'murmur-fetch-router linux-arm64 /tmp'
```

Deploy binary to a path outside `/tmp/murmur.d`:

```sh
bin="$(nix-shell --run 'murmur-fetch-router linux-arm64 /tmp')"
scp "$bin" router:/tmp/murmur.bin
ssh router 'cp /tmp/murmur.bin /usr/bin/murmur && chmod 755 /usr/bin/murmur'
```

Verify version, protocol set and config before restarting:

```sh
ssh router '/usr/bin/murmur -v'
ssh router '/usr/bin/murmur -t -d /tmp/murmur.d -f /etc/murmur/config.yaml'
```

The current binary reports `murmur 1.10.0`, `Protocol set: full`, tags
`with_low_memory`, `no_tailscale`, `no_zerotier`, `no_easytier`, `with_gvisor`
and must support `masque` for `WARP-DE`.

Restart only when explicitly requested/confirmed:

```sh
ssh router '/etc/init.d/murmur restart'
```

## Useful Read-Only Checks

```sh
ssh router '/root/proxy-ctl.sh status'
ssh router '/root/proxy-ctl.sh check'
ssh router 'netstat -lntp | grep -E "12342|12344"'
ssh router 'logread | grep murmur | grep -E "RuleSet\(vpn\)|RuleSet\(telegram\)|RuleSet\(warp\)|using VPN|using WARP|using PC-192.168.1.3|using DIRECT"'
ssh router 'ls -lh /tmp/murmur.d/cache.db /tmp/murmur.d/rules/ /tmp/murmur.d/providers/'
ssh router 'nft list chain inet fw4 pc_warp'
ssh router 'nft list chain inet fw4 prerouting_tproxy'
ssh router 'ip -br link; awg show'
```

Expected current routing (2026-12-29): no `awg*` interfaces; `vpn` and Telegram
domains go to `VPN`; `warp` domains go to `WARP` (`WARP-DE` MASQUE via `VPN-DE`,
then `VPN`); host `192.168.1.3` uses the `PC-192.168.1.3` select group.

## Reporting

Always report:

- Local validation result.
- Router-side validation result if a deploy happened.
- Whether a service restart was performed.
- Any warnings from `murmur -t` or `logread`.
