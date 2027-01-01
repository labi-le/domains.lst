# Murmur Install Guide

## Purpose

This file documents the OpenWrt router installation flow for `murmur`, the router's
proxy. It replaced `mihomo` on 2026-11-03 and took over the same ports (DNS `12344`,
tproxy `12342`), so `nftables` and `dnsmasq` are unchanged.

## Static Vs Runtime Layout

Static files (on flash):

- `/etc/murmur/config.yaml`
- `/etc/init.d/murmur`
- `/etc/config/murmur`
- `/etc/init.d/pbr`
- `/usr/bin/murmur` (the binary)
- `/etc/nftables.d/99-tproxy.nft` (rendered by pbr)

Mutable runtime files (in tmpfs, wiped on reboot):

- `/tmp/murmur.d/cache.db`
- `/tmp/murmur.d/rules/*.txt`
- `/tmp/murmur.d/providers/*.yaml`

The rule lists live in tmpfs on purpose: they are refetched weekly, and writing them
to flash every week costs erase cycles for no benefit. The cost is a boot window
where the lists are empty, which is why pbr (`START=97`) runs before the proxy
(`START=98`). A proxy started earlier matches nothing and sends every proxied domain
to `MATCH,DIRECT`.

Do not use `/tmp/murmur.d` as a temporary binary filename. It is the runtime
directory.

## The Build

The current `/usr/bin/murmur` is 26.3 MB and reports:

```
murmur 1.10.0 linux aarch64
Commit: 573b68b2a7b1
Protocol set: full
Use tags: with_low_memory, no_tailscale, no_zerotier, no_easytier, with_gvisor
```

`Protocol set: full` includes `masque`, which the router's `WARP-FOREIGN` proxy
requires. Earlier notes describing a `router-vvt` build without `extra-protocols`
no longer match the binary on the router. To build the same binary:

```sh
nix develop .#aarch64-musl --command bash -c '
  cargo build --locked --profile compact -p murmur --bin murmur \
    --no-default-features --features router \
    --target aarch64-unknown-linux-musl'
```

`router` is `extra-protocols`, `with_low_memory`, `with_gvisor`, `no_easytier`,
`no_tailscale` and `no_zerotier`. The overlay is 84.9 MiB; check `df -h /` before
replacing `/usr/bin/murmur`.

Installing it is then a plain file copy:

```sh
scp target/aarch64-unknown-linux-musl/compact/murmur router:/usr/bin/murmur
ssh router 'chmod 755 /usr/bin/murmur'
```

## Required Packages

OpenWrt 25.12 uses `apk`; the packages required by the current configuration are:

```sh
apk add dnsmasq-full stubby ca-bundle curl
```

The AmneziaWG packages (`kmod-amneziawg`, `amneziawg-tools`, `luci-proto-amneziawg`)
remain installed from the 25.12.7 upgrade, but no `awg*` interfaces are configured on
the router and they are not required for the current routing. `xz` is not needed: the
binary is a normal executable.

## Deploy the Binary and Service

Install `murmur` (`/usr/bin/murmur`, `/etc/init.d/murmur` with `--watch-config` and `nofile="4096 4096"`, and `/etc/config/murmur`) via the one-line OpenWrt installer:

```sh
ssh router 'sh -c "$(curl -fsSL https://raw.githubusercontent.com/labi-le/murmur/main/packaging/openwrt/install.sh)"'
```

Or install the `.ipk` package directly from `https://github.com/labi-le/murmur/releases/tag/Prerelease-Alpha`:

```sh
ssh router '
  ver=$(curl -fsSL https://github.com/labi-le/murmur/releases/download/Prerelease-Alpha/version.txt) &&
  curl -fsSL "https://github.com/labi-le/murmur/releases/download/Prerelease-Alpha/murmur_${ver}_aarch64_generic.ipk" -o /tmp/murmur.ipk &&
  opkg install /tmp/murmur.ipk &&
  rm -f /tmp/murmur.ipk
'
```

When deploying a locally compiled binary directly:

```sh
scp target/aarch64-unknown-linux-musl/compact/murmur router:/usr/bin/murmur
ssh router 'chmod 755 /usr/bin/murmur'
```

Verify the build the same way the init script does:

```sh
ssh router '/usr/bin/murmur -v'
```

## Deploy the Configuration

The router's active `/etc/murmur/config.yaml` uses `WARP-FOREIGN` (Cloudflare MASQUE
hybrid `h3-l4proxy` with psiphon helper), `PC`/`NOTEBOOK` selectors and the `VPN`/`WARP`
groups. The tracked snapshot keeps `<warp-private-key>` and `<warp-public-key>`
placeholders because the MASQUE key pair is not stored in this public repo. Do not
overwrite the router config blindly; fill the key placeholders from the live router
or restore the active file from a backup first.

```sh
# After filling the two key placeholders in /tmp/murmur.config.yaml:
wget https://raw.githubusercontent.com/labi-le/domains.lst/main/murmur/config.yaml -O /tmp/murmur.config.yaml &&
scp /tmp/murmur.config.yaml router:/etc/murmur/config.yaml

wget https://raw.githubusercontent.com/labi-le/domains.lst/main/pbr -O /tmp/pbr &&
scp /tmp/pbr router:/etc/init.d/pbr &&
ssh router 'chmod +x /etc/init.d/pbr'

wget https://raw.githubusercontent.com/labi-le/domains.lst/main/proxy-ctl.sh -O /tmp/proxy-ctl &&
scp /tmp/proxy-ctl router:/root/proxy-ctl.sh &&
ssh router 'chmod +x /root/proxy-ctl.sh'
```

## Validate Config

`murmur` supports these flags:

- `-d, --home-dir PATH`
- `-f, --config FILE`
- `-t, --test`
- `-v, --version`

Validate the active config against the tmpfs runtime directory:

```sh
ssh router '/usr/bin/murmur -t -d /tmp/murmur.d -f /etc/murmur/config.yaml'
```

## Local Dev Shell

Use the repository `shell.nix` before copying config changes to the router:

```sh
nix-shell
```

Useful commands inside the shell:

```sh
murmur-yaml-check
murmur-validate
murmur-deploy-config
murmur-fetch-router
murmur-deploy
```

`murmur-deploy-config` and `murmur-deploy` refuse to run while `murmur/config.yaml`
still contains the `<warp-private-key>` / `<warp-public-key>` placeholders. Copy the
live keys into a local working copy for `murmur-validate` or `murmur-deploy`, but do
not commit them.

Equivalent explicit commands:

```sh
yq '.' murmur/config.yaml >/dev/null
scp murmur/config.yaml router:/etc/murmur/config.yaml
```

## Start Services

```sh
ssh router '/etc/init.d/murmur enable && /etc/init.d/murmur restart'
ssh router '/etc/init.d/pbr enable && /etc/init.d/pbr start'
```

## Verification

### Router-Side Checks

The admin helper runs all of them:

```sh
ssh router '/root/proxy-ctl.sh check'
```

Expected output:

```
  OK   DNS is listening on 12344
  OK   tproxy is listening on 12342
  OK   murmur is running
  OK   <domain> resolves to the fake IP <ip>
  OK   <domain> resolves to the real IP <ip>
```

Manual equivalents:

```sh
ssh router 'netstat -lntp | grep -E "12342|12344"'
ssh router 'ls -lh /tmp/murmur.d/rules/ /tmp/murmur.d/cache.db'
ssh router 'dig +short rutracker.org @127.0.0.1 -p 12344'
ssh router 'nft list chain inet fw4 prerouting_tproxy'
```

The TPROXY counters must grow. If they stay at zero, the LAN traffic is not being
intercepted even though the DNS answers look correct.

### LAN Client Checks

```sh
curl -vk https://rutracker.org
curl -vk https://chatgpt.com
```

### Log Checks

```sh
ssh router 'logread | grep murmur | grep -E "RuleSet\(vpn\)|RuleSet\(warp\)|using VPN|using WARP|using DIRECT"'
```

Expected current routing behavior (2027-01-01, no `awg*` interfaces):

- `vpn` domains -> `VPN` -> `VPN-ALL-AUTO` over `stable`; both probes use `http://cp.cloudflare.com/generate_204`
- `warp` domains -> `WARP` -> `VPN` fallback; probe `https://example.com/`
- Telegram -> `VPN` (`telegram` and `telegram_ip` rule sets)
- host `192.168.1.3` -> `PC` select group (`PASS`, `WARP`, `DIRECT`, `WARP-FOREIGN`, `VPN`), managed by `pc-warp-follow`
- `ru.byesu.com` -> `DIRECT`

### WARP-FOREIGN and the psiphon helper

`WARP-FOREIGN` uses `network: h3-l4proxy`, `udp: true`, `initial-mtu: 1400`, automatic
`mtu`, `l4-connections: 8`, `congestion-controller: cubic` and:

```yaml
handshake-via: "socks5h://FI@192.168.1.2:1081"
handshake-timeout: 60
```

The helper is the `psiphon-proxy` gateway at `192.168.1.2:1081`
(`https://github.com/labi-le/psiphon-proxy`). It selects the region from the SOCKS5
username, caches the Psiphon `AvailableEgressRegions` list, and keeps at most four
region processes with LRU eviction. The helper carries only the QUIC handshake and
migration; TCP uses pooled HTTP/3 L4 connections, UDP/QUIC uses the CONNECT-IP TUN
stack, and payload goes direct with the Finland exit after migration. The current
Psiphon region list includes `FI`, `LT`, `PL`, `DE` and other European/US regions;
`EE`, `LV` and CIS codes are absent and fail fast once the list is cached.

## Firmware Upgrades

The configuration and `/usr/bin/murmur` are listed in `/etc/sysupgrade.conf`, so a
firmware upgrade keeps them. See `OPENWRT_UPGRADE.md` for the OpenWrt 25.12.7
U-Boot mod layout and upgrade procedure. The repo snapshot still has placeholder
WARP keys; restore the live key pair after any reinstall from git.

```sh
ssh router 'cat /etc/sysupgrade.conf'
```

## References

- murmur releases: `https://github.com/labi-le/murmur/releases/tag/Prerelease-Alpha`
- The proxy's own documentation: `https://github.com/labi-le/murmur/tree/main/docs`
