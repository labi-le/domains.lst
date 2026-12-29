# Reference Map

## Repo -> Router

| repo path | router path | role | state |
| --- | --- | --- | --- |
| `murmur/config.yaml` | `/etc/murmur/config.yaml` | Main murmur static config. Repo snapshot still holds the earlier `awg`-based version; router active config (2026-12-29) uses `WARP-DE` MASQUE via `VPN-DE`, `VPN-ALL-AUTO`, and the `PC-192.168.1.3` group, with no `awg` interfaces, and carries MASQUE key material not stored in the repo | static |
| `murmur/init.d` | `/etc/init.d/murmur` | Procd service script | static |
| `murmur/config` | `/etc/config/murmur` | UCI service settings for murmur (`ifaces 'wan'` on the router) | static |
| `pbr` | `/etc/init.d/pbr` | Regenerates the rule files and the TPROXY IP set; the proxy reloads the files itself | static |
| `proxy-ctl.sh` | `/root/proxy-ctl.sh` | Admin helper: status, check, restart, refresh | static |
| `ytsteer.sh` | `/usr/bin/ytsteer` | googlevideo source-port steering: learn, refresh, daemon, install/remove | static |
| `ytsteer.sh` | `/etc/init.d/ytsteer` | Procd service for the steering daemon, installed by `ytsteer.sh install` | static |
| `ytsteer.sh` | `/etc/dnsmasq.conf` (two `nftset=` lines) | Feeds `*.googlevideo.com` and YouTube UI A answers to `table inet ytsteer` | static |
| `external-dns` | `/etc/init.d/external-dns` | Updates external router DNS record in UCI/dnsmasq | static |
| `youtube-ipv6-block` | `/etc/init.d/youtube-ipv6-block` | IPv6 blocking helper for YouTube | static |
| `(not tracked)` | `/usr/bin/murmur` | The binary: `murmur 1.10.0`, 26.3 MB, protocol set full (includes `masque`) | binary |
| `(not tracked)` | `/etc/nftables.d/80-pc-warp.nft` | Router-only chain `pc_warp` forcing `192.168.1.3` external TCP/UDP into murmur; not in repo and not in `/etc/sysupgrade.conf` | static |
| `(not tracked)` | `/tmp/murmur.d/cache.db` | murmur mutable cache database | runtime |
| `(not tracked)` | `/tmp/murmur.d/rules/*.txt` | Rule lists, written by pbr, reloaded by murmur on change | runtime |
| `(not tracked)` | `/tmp/murmur.d/providers/*.yaml` | Downloaded proxy-provider cache | runtime |
| `(not tracked)` | `/etc/nftables.d/99-tproxy.nft` | TPROXY rules, rendered by pbr | generated |

### Removed

mihomo was removed from the router and from this repository on 2026-11-03. Its
files remain in git history (`git log --all -- mihomo/`).

## Sources

| consumer | kind | url | purpose |
| --- | --- | --- | --- |
| `pbr` | realip rule set | `https://raw.githubusercontent.com/labi-le/domains.lst/refs/heads/main/realip.txt` | Domains that must bypass the proxy |
| `pbr` | VPN rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Categories/geoblock.lst` | Base geoblock VPN domains |
| `pbr` | VPN rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Services/google_ai.lst` | AI service VPN domains |
| `pbr` | VPN rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Services/tiktok.lst` | TikTok VPN domains |
| `pbr` | VPN rule set | `https://raw.githubusercontent.com/labi-le/domains.lst/refs/heads/main/custom-set.txt` | Local custom VPN domains |
| `pbr` | Telegram rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Services/telegram.lst` | Telegram domains |
| `pbr` | WARP rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Categories/block.lst` | Base blocked domains for WARP |
| `pbr` | WARP rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Categories/porn.lst` | Porn domains for WARP |
| `pbr` | WARP rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Categories/anime.lst` | Anime domains for WARP |
| `pbr` | WARP rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Categories/news.lst` | News domains for WARP |
| `pbr` | WARP rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Services/twitter.lst` | Twitter/X domains for WARP |
| `pbr` | WARP rule set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Services/meta.lst` | Meta domains for WARP |
| `pbr` | WARP rule set | `https://raw.githubusercontent.com/labi-le/domains.lst/refs/heads/main/custom-set_cis.txt` | Local custom CIS domains for WARP |
| `pbr` | TPROXY IP set | `https://raw.githubusercontent.com/itdoginfo/allow-domains/refs/heads/main/Subnets/IPv4/telegram.lst` | Telegram IPv4 ranges |
| `pbr` | TPROXY IP set | `https://raw.githubusercontent.com/routir/unblock/refs/heads/main/services/viber-ip-de.lst` | Viber IPv4 ranges |
| `pbr` | TPROXY IP set | `https://raw.githubusercontent.com/labi-le/domains.lst/refs/heads/main/custom-ip-warp.txt` | Manual IP ranges for WARP; currently empty after direct shaping disappeared |
| `murmur` | proxy-provider | `http://192.168.1.2:7008/stable.txt` | Pre-filtered node list from the sub-preprocessor |
| `murmur` | provider health check | `http://cp.cloudflare.com/generate_204` | Health check for nodes in `stable` |
| `murmur` | URL test | `https://browser.yandex.ru/generate_204` | Probe URL for `VPN-ALL-AUTO` and `VPN-DE` |
| `murmur` | fallback health | `https://platform.claude.com/` | Probe URL for the `VPN` group |
| `murmur` | fallback health | `http://captive.apple.com/` | Off-net probe URL for the `WARP` group |
