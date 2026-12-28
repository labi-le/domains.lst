---
name: pbr-custom-list
description: Use when adding or removing a domain in custom-set.txt or custom-set_cis.txt, i.e. deciding which traffic pbr and murmur route through the foreign VPN, WARP, or direct. Covers the push-to-GitHub requirement, applying on the router, and verification.
---

# Pbr Custom Lists

Two hand-maintained lists feed pbr's rule sets. Each is downloaded by URL from
this repository, so a local edit is inert until it is pushed and applied.

- `custom-set.txt` — concatenated with `geoblock.lst`, `google_ai.lst`,
  `tiktok.lst` and others into the `vpn` rule set: domains that must leave via
  the **VPN** group. Think services that are SNI-filtered by the ISP, or simply
  want a foreign egress.
- `custom-set_cis.txt` — concatenated into the `warp` set together with
  `block.lst`, `porn.lst`, `anime.lst`, `news.lst`, `twitter.lst` and `meta.lst`:
  domains routed via `WARP` (currently `WARP-DE` MASQUE via `VPN-DE`, then `VPN`).

Pick the list from the desired route, not from the name: "custom" is not
"foreign", and `cis` is not "domestic".

## Add or remove a domain

```sh
cd ~/PhpstormProjects/domains.lst
printf '%s\n' 'example.com' >> custom-set.txt      # or custom-set_cis.txt
```

Commit and push the change. The push is required: `pbr` fetches

```
https://raw.githubusercontent.com/labi-le/domains.lst/refs/heads/main/custom-set.txt
```

so without a push the router keeps reading the published copy. Verify the
published file before touching the router:

```sh
curl -s https://raw.githubusercontent.com/labi-le/domains.lst/refs/heads/main/custom-set.txt | tail
```

## Apply

```sh
ssh router '/etc/init.d/pbr start'
```

Cron also runs it weekly at 06:00 on Sunday (`0 6 * * 0 /etc/init.d/pbr start`),
so an unapplied change lands then on its own. Running it by hand makes it
effective now.

The fetch is fail-safe: if any source in a set returns nothing, the whole set
keeps its previous contents rather than installing a shrunken list. A warning in
the output that names a source is therefore informative, not fatal.

`pbr` rewrites the files under `/tmp/murmur.d/rules`; murmur watches them and
reloads by itself (`[Provider] <name>'s content update`), so no proxy restart,
no reconnect storm.

## Verify

```sh
ssh router 'grep -n "example" /tmp/murmur.d/rules/vpn.txt'
```

Entries are rewritten as `+.example.com`, so match with the plus-dot form. Then
confirm the routing decision from the log:

```sh
ssh router 'logread | grep -E "pbr|RuleSet\(vpn\)|RuleSet\(warp\)" | tail'
```

## Reporting

Always report: which list the domain went to and why, the commit, whether
`pbr start` was run on the router (it rewrites the rule sets; murmur reloads
them on its own), and the entry count of the affected set before and after.
