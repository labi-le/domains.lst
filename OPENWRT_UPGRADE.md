# Router firmware and upgrade notes

Current primary router state as of 2026-12-29:

- Xiaomi Redmi AX6000, MT7986A, 128 MiB SPI NAND.
- OpenWrt 25.12.7 `r33553-be3d18fc70`, kernel `6.12.122`.
- U-Boot mod layout, one UBI partition at `mtd5` (`0x07a80000`, 122.5 MiB).
- Overlay is `/dev/ubi0_4`: 84.9 MiB total, 48.8 MiB used, 31.7 MiB free.
- Previous stock layout on 24.10.4 had a 37.1 MiB overlay, 21.4 MiB used, 13.7 MiB free.
- Routing: no `awg*` interfaces are configured; `/etc/config/network` has no AmneziaWG sections and `awg show` is empty. The AmneziaWG packages remain installed but unused. `/usr/bin/murmur` is `murmur 1.10.0` (26.3 MB, `Protocol set: full`); active routing is `WARP-DE` MASQUE via `VPN-DE`, `VPN-ALL-AUTO` over `stable`, and the `PC-192.168.1.3` group fed by the `pc_warp` chain in `/etc/nftables.d/80-pc-warp.nft`.

## Layout

| | Stock layout | U-Boot mod layout |
| --- | --- | --- |
| Partitions | `BL2`, `Nvram`, `Bdata`, `Factory`, `FIP`, `crash`, `crash_log`, `ubi_kernel` 30 MiB, `ubi` 80 MiB | `BL2`, `Nvram`, `Bdata`, `Factory`, `FIP`, `ubi` 122.5 MiB |
| Flash room | 37.1 MiB overlay | 84.9 MiB overlay |
| Vendor restore | normal sysupgrade path | requires saved raw BL2/FIP/Nvram/Bdata/Factory and serial or TFTP recovery |

The U-Boot mod layout has UBI volumes `ubootenv`, `ubootenv2`, `recovery`, `production` and `rootfs_data`. Recovery image is stored in the `recovery` volume. Automatic TFTP recovery looks for `openwrt-mediatek-filogic-xiaomi_redmi-router-ax6000-ubootmod-initramfs-recovery.itb` at `192.168.1.254` over wired LAN.

Do not copy stock `/etc/fw_env.config`, `/etc/fw_sys.config` or `/etc/config/ubootenv` into the U-Boot mod system. The U-Boot mod layout stores its environment in UBI volumes; the stock files point at `/dev/mtd1` and `/dev/mtd2`.

## Upgrade path

The upgrade went from 24.10.4 stock layout to 25.12.7 U-Boot mod layout:

1. Save raw `BL2`, `Nvram`, `Bdata`, `Factory`, `FIP` and the previous `ubi_kernel` partition.
2. Write `openwrt-...-ubootmod-initramfs-factory.ubi` to `/dev/mtd7` with `ubiformat`, then reboot into the temporary initramfs.
3. In initramfs, load `kmod-mtd-rw`, format `/dev/mtd5`, create `ubootenv`, `ubootenv2` and 10 MiB `recovery` volumes, write the recovery image, then write `preloader.bin` to `BL2` and `bl31-uboot.fip` to `FIP`.
4. Install `openwrt-...-ubootmod-squashfs-sysupgrade.itb` with `sysupgrade -n`.
5. Restore the configuration backup, excluding `etc/fw_env.config`, `etc/fw_sys.config` and `etc/config/ubootenv`.
6. Install the offline package pool, custom packages and post-upgrade fixes.

The detailed procedure and recovery notes are also stored with the staging artifacts under `/home/drive/sync/backup/openwrt-25.12.7-ubootmod/UPGRADE-ubootmod.md`.

## 25.12 changes that affected this router

### apk and package installation

- 25.12 uses `apk`; `opkg` is gone.
- The stock 25.12.7 image has ordinary `dnsmasq` without `nftset`. The router uses `dnsmasq-full` 2.93: preserve `/etc/config/dhcp`, run `apk del dnsmasq`, install `dnsmasq-full`, then restore the saved `dhcp` config.
- Offline installation uses:
  `apk --allow-untrusted --no-network --force-non-repository add ...`
- The offline pool has 166 packages. Custom packages are AmneziaWG 3.1 (`kmod-amneziawg`, `amneziawg-tools`, `luci-proto-amneziawg`), `nfqws2-keenetic` 1.6.5 and `ytsteer` 0.1.1-r1. The pool describes the 2026-12-26 upgrade; the AmneziaWG packages are still installed on 2026-12-29, but no `awg` interfaces are configured.
- `amneziawg-tools` depends on `ip`; `ip-tiny` must be in the pool. `ip-full` satisfies the same dependency but conflicts with `ip-tiny`.
- `/etc/dnsmasq.conf` is not covered by sysupgrade keep files. Restore it separately; it must contain `filter-rr=HTTPS` and the two ytsteer `nftset=` lines.
- `kmod-nft-tproxy` is absent from the stock 25.12.7 image. On first boot `fw4` cannot load `/etc/nftables.d/99-tproxy.nft` until the package pool is installed. Run `/etc/init.d/firewall restart` after installing the pool.
- Netifd only loads `proto_amneziawg` at startup. At upgrade time, `ifup awg1` or `ifup awg2` immediately after package installation failed with no device; enable services and reboot, then check interfaces. No `awg` interfaces are configured now.

### AmneziaWG 3.1 (historical, upgrade-time state)

These notes describe the 2026-12-26 upgrade. As of 2026-12-28 no `awg0`, `awg1` or
`awg2` interface remains in `/etc/config/network`; `awg show` is empty. The
AmneziaWG packages are still installed but unused.

- Kernel `6.12.122` uses `kmod-amneziawg` 3.1.20261113.02 and `amneziawg-tools` 3.1.20260812-r1.
- `awg2` works with its existing profile.
- `awg1` did not complete a handshake with its old profile: `awg_jc=4` and fixed `listen_port=1180`. The working profile uses `awg_jc=6`, keeps `awg_jmin=40` and `awg_jmax=70`, removes fixed `listen_port`, and keeps the original endpoint.
- `awg0` remains down with `auto=0`, as before the upgrade.
- Verify both tunnels with `awg show` after reboot.

### nfqws2-keenetic 1.6.5

- Package 1.6.5 renamed its blob files.
- The existing config references blobs from `zapret-discord-youtube 1.10.2`. Restore these files into `/etc/nfqws2/blobs/`:
  `quic_initial_www_google_com.bin`, `tls_clienthello_www_google_com.bin`, `tls_clienthello_max_ru.bin`, `stun.bin`, `quic_initial_steamcommunity_com.bin`, `quic_initial_4pda_to.bin`.
- Restore `lists/list-google.txt` as `/etc/nfqws2/lists/google.list`.
- Without these files the service exits with `cannot access file '/etc/nfqws2/blobs/quic_initial_www_google_com.bin'`.

### banip

- With `wan6` disabled, banip 1.9.2 exits with `no wan interface 'wan6'` when `ban_protov6=1` and `ban_ifv6='wan6'`.
- Set `banip.global.ban_protov6=0` and remove `ban_ifv6`.
- The default `tor` feed URL (`dan.me.uk`) fails from the router with an SSL record error. `/etc/banip/banip.feeds` points `tor` at `https://check.torproject.org/torbulkexitlist`; the file is listed in `/etc/sysupgrade.conf` so the override survives upgrades. The `tor.v4` feed loads successfully.

### miniupnpd

- Config lives in `/etc/config/upnpd`.
- The boot STUN lookup fails before WAN/DNS is ready. Set `upnpd.config.external_iface='wan'` and `upnpd.config.use_stun='0'`; WAN has a public address directly.
- `/etc/init.d/miniupnpd` is patched to return without starting procd when the `wan` device is not available yet. The `50-miniupnpd` hotplug handler starts the service after `ifup wan`; this removes the early failed instance and the `external interface not found` startup error. The patched init script is listed in `/etc/sysupgrade.conf`.

### Flow offloading

- `cloud.stencil.so` is blocked without the `nfqws2` desync path; it is not a Cloudflare routing failure. With working nfqws2 it works directly without a `vpn` rule.
- `fw4` must not offload a flow into the flowtable before nfqws2's `connbytes` windows finish, otherwise the flow bypasses NFQUEUE and stalls after about 20 KB. The control test:
  - flow offload off, nfqws2 stopped: request times out completely;
  - flow offload off, nfqws2 running: HTTP 200, full JS asset `177695` bytes in about 0.05 s;
  - flow offload on without the delayed rule, nfqws2 running: stalls after about 20 KB.
- The router uses the same fix idea as `StressOzz/Zapret-Manager`: patch `/usr/share/firewall4/templates/ruleset.uc` to delay offload until enough packets have passed:
  `meta l4proto { tcp, udp } ct original packets ge 128 flow offload @ft;`
  The threshold is 128 because this router's nfqws2 rules process up to 64 original TCP packets and 15 reply packets. Zapret-Manager uses 30 for its own packet window.
- With the delayed rule, `firewall.@defaults[0].flow_offloading='1'` and `firewall.@defaults[0].flow_offloading_hw='1'` work with nfqws2; stencil JS returns 200 and `177695` bytes after reboot, and 2 MB from Cloudflare downloads in about 0.1 s.
- `/usr/share/firewall4/.../ruleset.uc` belongs to the firewall4 package and can be replaced by a sysupgrade or firewall4 update. Reapply with `flow-offload-fix.sh`, or fall back to `flow_offloading='0'` and `flow_offloading_hw='0'`.

### User shell and SSH

- The original root shell is `/usr/bin/fish`. Do not restore `/etc/passwd` with that shell before the `fish` package is installed; otherwise dropbear/sshd cannot execute commands and the router looks inaccessible over SSH.
- After installation restore the shell with:
  `sed -i 's|^root:x:0:0:root:/root:/bin/ash$|root:x:0:0:root:/root:/usr/bin/fish|' /etc/passwd`
- OpenSSH listens on port 22; dropbear listens on port 2222.
- The root password and SSH keys are not stored in this repository.

### Current services and checks

Enabled services include `dnsmasq`, `firewall`, `murmur` (`S98`), `pbr` (`S97`), `ytsteer` (`S99`), `nfqws2-keenetic` (`S51`), `banip`, `stubby`, `watchcat`, `miniupnpd`, `sshd`, `dropbear`, `cron`, `uhttpd` and `wpad`. The current root cron has one entry: `0 6 * * 0 /etc/init.d/pbr start`.

Checks used after the upgrade (2026-12-26, includes the then-existing awg interfaces):

```sh
cat /etc/openwrt_release
uname -r
cat /proc/mtd
df -h /overlay
awg show
nft list tables
dnsmasq --version
/etc/init.d/miniupnpd status
/etc/init.d/nfqws2-keenetic status
ytsteer status
/etc/init.d/banip status
```

Current routing checks (2026-12-29):

```sh
/usr/bin/murmur -v
uci show network | grep -i amneziawg || echo "no awg interfaces"
awg show
nft list chain inet fw4 pc_warp
nft list chain inet fw4 prerouting_tproxy
cat /etc/config/murmur
```

Expected results include `table inet fw4`, `table inet ytsteer`, `table inet banIP`, `nftset` in the dnsmasq compile options, and `legacy` in `iptables --version`.

## Backups and staging

- Pre-upgrade config backup: `/home/drive/sync/backup/backup-router-2026-12-26.tar.gz`
- Post-ubootmod config backup: `/home/drive/sync/backup/backup-router-2026-12-26-post-ubootmod.tar.gz`
- Post-ubootmod package list and U-Boot environment: `/home/drive/sync/backup/backup-router-2026-12-26-post-ubootmod.packages.txt` and `.uboot-env.txt`
- Stock 25.12.7 staging, rollback image and pool: `/home/drive/sync/backup/openwrt-25.12.7/`
- U-Boot mod artifacts, raw partition backups, `kmod-mtd-rw`, package pool and helper: `/home/drive/sync/backup/openwrt-25.12.7-ubootmod/`
- Spare ASUS TUF-AX4200 was also updated to 25.12.7 stock layout and has its own backup under `/home/drive/sync/backup/backup-openwrt-tuf-ax4200-2026-12-26*` and staging under `/home/drive/sync/backup/openwrt-25.12.7-tuf-ax4200/`.

Both staging directories contain `SHA256SUMS`; verify with `sha256sum -c SHA256SUMS` before flashing or restoring.

## ytsteer packaging

The router uses the `ytsteer` 0.1.1-r1 `.apk` built against the OpenWrt 25.12.7 SDK (`mediatek/filogic`, gcc 14.3.0, musl). The `ytsteer` repository keeps `scripts/make-apk.sh` and `scripts/build-openwrt.sh` for this target; `make-ipk.sh` was removed because 25.12 uses apk.

## Remaining known issues

- `/etc/init.d/pbr status` prints its usage; use `pbr start` or inspect `/tmp/murmur.d/rules` and `nft` tables instead.
- `/etc/nftables.d/80-pc-warp.nft` (the `pc_warp` chain for `192.168.1.3`) is not tracked in this repository and not listed in `/etc/sysupgrade.conf`; a firmware upgrade drops it until it is restored manually or added to the keep list.
- The tracked `murmur/config.yaml` and `murmur/config` still describe the earlier awg-based setup (`ifaces 'wan awg0 awg1'`); the router active config uses `ifaces 'wan'`, `WARP-DE`/`VPN-DE` and the `PC-192.168.1.3` group. Do not deploy the repo config over the router without reconciling that, and do not commit the router's MASQUE key material.
- Historical (no longer applicable on 2026-12-29): `awg1` needed `awg_jc=6` and no fixed `listen_port` on AmneziaWG 3.1.
