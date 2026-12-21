# Firewall

Owned by the `firewall` role (`roles/firewall/templates/firewall.j2`), which
renders the whole managed `/etc/config/firewall` and only restarts when the file
differs.

## Modes

- **Router** — hardened defaults (drop invalid, SYN-flood protection, no flow
  offloading), a `wan` zone (masquerading, reject input/forward) and one
  **default-deny** zone per enabled VLAN (`input REJECT`, `forward REJECT`).
  There are no built-in rule blocks and no broad forwardings: every accept is
  in `firewall.rule`.
- **AP** — no zones at all: a fully permissive LAN-only firewall, since the main
  router enforces policy at L2.

## Custom rules

`firewall.rule` is the single firewall policy, using the raw
`/etc/config/firewall` `config rule` option names. The role replaces the stock
`/etc/config/firewall` sections with the rendered file, so no system rule
survives to shadow a custom one; it keeps `/etc/config/firewall.orig` once for
rollback. The `src` and `dest` names must be enabled VLANs (or `wan`, or `*` for
any destination); `dest: ""` is a router-input rule.

Each entry uses: `sid`, `name`, `src`, `dest`, `proto`, `dest_port`, `target`,
`family`, `enabled`, `icmp_type`, `limit`, `src_ip`, `dest_ip`.

```yaml
firewall:
  rule:
    - { sid: wan_allow_icmp, name: WAN-Allow-ICMP, src: wan, dest: "", proto: [icmp], dest_port: "", target: ACCEPT, family: ipv4, icmp_type: [echo-request] }
    - { sid: lan_allow_ssh, name: LAN-Allow-SSH, src: lan, dest: "", proto: [tcp], dest_port: "22", target: ACCEPT }
    - { sid: lan_to_wan_all, name: LAN-to-WAN-All, src: lan, dest: wan, proto: [all], dest_port: "", target: ACCEPT }
    - { sid: prod_to_nas_smb, name: PROD-to-NAS-SMB, src: prod, dest: lan, proto: [tcp], dest_port: "445", target: ACCEPT, dest_ip: "192.0.2.11" }
    - { sid: dev_block_public_dns, name: DEV-Block-Public-DNS, src: dev, dest: wan, proto: [udp, tcp], dest_port: "53", target: REJECT }
```

Router-input rules can narrow `dest_ip` (for example UDP 5353 to the mDNS
multicast address `224.0.0.251`); inter-VLAN rules target a VLAN with `dest`
and narrow the host with `dest_ip`. A printer on `iot` therefore needs one
accept per service (TCP 631 IPP, 9100 JetDirect, 515 LPD) from `lan`, not a
broad `lan` to `iot` forwarding.

The `*-Allow-DHCP` rules must stay router-input rules with `dest: ""` and no
`dest_ip`: initial DHCPDISCOVER/REQUEST goes to the limited broadcast
`255.255.255.255`, so narrowing the destination to the router address drops it.
The VLAN zone and `dest_port: "67"` already scope the rule to the DHCP server.

`proto` follows fw4's own semantics: a missing `proto` becomes `tcpudp`, so a
rule renders one TCP and one UDP rule and a rule named `*-All` with `proto: []`
carries no ICMP (and no GRE, ESP or any other protocol). Write `[all]` to match
every protocol — it renders `list proto 'all'` — or name the protocols
(`[tcp, udp]`, `[icmp]`, `[udp]`).

ICMP is a protocol of its own: a broad `[tcp, udp]` accept does not carry ping,
and `[all]` does. `icmp_type` narrows an ICMP entry (`[echo-request]` for ping
input). `dport: ""` matches every port. Rules are rendered in list order, so put
a broad accept after the specific rejects it must not shadow. The base WAN
ICMP/ICMPv6/DHCPv6 rules are part of this list; omitting them breaks IPv6/WAN
control traffic.

## Port forwards

`firewall.redirect` renders raw DNAT `config redirect` entries (public WAN
port → a VLAN host), e.g. a qBittorrent peer port on the `dmz` macvlan. It needs
a public WAN IPv4 (or a public VPS/WireGuard tunnel); a CGNAT WAN has no
inbound IPv4. For IPv6, add a `firewall.rule` entry with
`src: wan`, `dest: dmz`, `dest_port: <peer port>`, `family: ipv6` instead.

```yaml
firewall:
  redirect:
    - { sid: qbt_bt, name: QBT-BT, src: wan, src_dport: "51413", dest: dmz, dest_ip: "192.0.2.87", dest_port: "51413", proto: [tcp, udp], family: ipv4 }
```

`src_dport` is the public port and `dest_port` is the port the host actually
listens on; they may differ. The matching `firewall.rule` entry must allow the
translated `dest_port`, because the forward chain sees the packet after DNAT.

When `network.ipv6.enabled` is false, IPv6 filtering is disabled entirely. When
openNDS manages a captive-portal zone, that zone is authorised by openNDS
(nftables fwmark) instead of an fw4 forwarding, so the custom list only needs the
portal/DNS/DHCP input rules (see [services.md](services.md)).
