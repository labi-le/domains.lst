# network-tools

###### [spasibo](https://github.com/itdoginfo/domain-routing-openwrt)

#### murmur (the router's proxy)

murmur replaced mihomo as the router's proxy. It takes over the same ports
(DNS `12344`, tproxy `12342`), so nftables and dnsmasq are unchanged.

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/labi-le/murmur/main/packaging/openwrt/install.sh)"

mkdir -p /etc/murmur /tmp/murmur.d/rules &&
wget https://raw.githubusercontent.com/labi-le/domains.lst/main/murmur/config.yaml -O /etc/murmur/config.yaml &&
service murmur enable &&
service murmur restart
```

#### pbr

Fetches the rule lists, writes the nft rules, restarts the proxy.

```sh
wget https://raw.githubusercontent.com/labi-le/domains.lst/main/pbr -O /etc/init.d/pbr &&
chmod +x /etc/init.d/pbr &&
service pbr enable &&
service pbr start
```

#### runtime layout

```text
/usr/bin/murmur           -> the binary
/etc/murmur/config.yaml   -> static config, on flash
/tmp/murmur.d/cache.db    -> mutable cache
/tmp/murmur.d/rules/*     -> rule lists, refetched by pbr and reloaded on change
/tmp/murmur.d/providers/* -> downloaded proxy providers
```

The rule lists are deliberately kept in tmpfs: they are refetched weekly and would
otherwise cost a flash erase cycle every time. The binary lives on flash like any
other package because it has to exist before the network is up.

The current router runs the U-Boot mod layout with an 84.9 MB overlay. `/usr/bin/murmur`
is 26.3 MB and reports `murmur 1.10.0` with `Protocol set: full`
(`with_low_memory`, `no_tailscale`, `no_zerotier`, `no_easytier`, `with_gvisor`);
`masque` is available and used by `WARP-FOREIGN`. `WARP-FOREIGN` uses pooled
HTTP/3 L4 connections for TCP and CONNECT-IP for UDP, with the QUIC handshake
passing through the `psiphon-proxy` helper at `192.168.1.2:1081`
(`socks5h://FI@192.168.1.2:1081`). Payload goes direct after migration while the
exit stays `FI`. The helper repo is `https://github.com/labi-le/psiphon-proxy`.
No `awg*` interfaces are configured; see `ARCHITECTURE.md` for the active routing
and `OPENWRT_UPGRADE.md` for the layout, upgrade and recovery notes.

#### proxy-ctl

```sh
wget https://raw.githubusercontent.com/labi-le/domains.lst/main/proxy-ctl.sh -O /root/proxy-ctl.sh &&
chmod +x /root/proxy-ctl.sh

/root/proxy-ctl.sh status   # show the state
/root/proxy-ctl.sh check    # verify DNS, tproxy and the fake-IP routing
/root/proxy-ctl.sh restart  # restart the proxy and flush the DNS cache
/root/proxy-ctl.sh refresh  # refetch the rule lists and rewrite the nft rules
```

#### weekly refresh

```sh
sh -c '(crontab -l 2>/dev/null; echo "0 6 * * 0 /etc/init.d/pbr start") | crontab -'
```

#### firmware upgrades

The proxy files, including `/usr/bin/murmur`, are listed in `/etc/sysupgrade.conf`,
so a firmware upgrade keeps the configuration and the binary. See
`OPENWRT_UPGRADE.md` for the current OpenWrt 25.12.7 U-Boot mod upgrade notes.
`murmur/config.yaml` in git keeps `<warp-private-key>` / `<warp-public-key>`
placeholders; restore the live WARP key pair before reinstalling from the repo.

#### block ipv6 youtube

```sh
wget https://raw.githubusercontent.com/labi-le/domains.lst/main/youtube-ipv6-block -O /etc/init.d/youtube-ipv6-block &&
chmod +x /etc/init.d/youtube-ipv6-block &&
service youtube-ipv6-block enable &&
service youtube-ipv6-block start
```

#### external-dns

```sh
wget https://raw.githubusercontent.com/labi-le/domains.lst/main/external-dns -O /etc/init.d/external-dns &&
chmod +x /etc/init.d/external-dns &&
service external-dns enable &&
service external-dns start
```
