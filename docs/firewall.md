# Firewall

Owned by the `firewall` role (`roles/firewall/templates/firewall.j2`), which
renders the whole managed `/etc/config/firewall` and only restarts when the file
differs. `firewall` is a [dangerous slice](../AGENTS.md): a bad rule can lock
you out of SSH/LuCI.

## Modes

- **Router** — hardened defaults (drop invalid, SYN-flood protection, no flow
  offloading), a `wan` zone (masquerading, reject input/forward) and one
  **default-deny** zone per enabled VLAN (`input REJECT`, `forward REJECT`).
  There are no built-in rule blocks and no broad forwardings: every accept is
  in `firewall.custom_rules`.
- **AP** — no zones at all: a fully permissive LAN-only firewall, since the main
  router enforces policy at L2.

## Custom rules

`firewall.custom_rules` is the single firewall policy. The role replaces the
stock `/etc/config/firewall` sections with the rendered file, so no system rule
survives to shadow a custom one; it keeps `/etc/config/firewall.orig` once for
rollback. The `src` and `dest` names must be enabled VLANs (or `wan`, or `*` for
any destination); `dest: ""` is a router-input rule.

Each entry uses: `sid`, `name`, `src`, `dest`, `proto`, `dport`, `target`,
`family`, `enabled`, `icmp_type`, `limit`, `src_ip`, `dest_ip`.

```yaml
firewall:
  custom_rules:
    - { sid: wan_allow_icmp, name: WAN-Allow-ICMP, src: wan, dest: "", proto: [icmp], dport: "", target: ACCEPT, family: ipv4, icmp_type: [echo-request] }
    - { sid: lan_allow_ssh, name: LAN-Allow-SSH, src: lan, dest: "", proto: [tcp], dport: "22", target: ACCEPT }
    - { sid: lan_to_wan_all, name: LAN-to-WAN-All, src: lan, dest: wan, proto: [all], dport: "", target: ACCEPT }
    - { sid: prod_to_nas_smb, name: PROD-to-NAS-SMB, src: prod, dest: lan, proto: [tcp], dport: "445", target: ACCEPT, dest_ip: "10.0.10.11" }
    - { sid: dev_block_public_dns, name: DEV-Block-Public-DNS, src: dev, dest: wan, proto: [udp, tcp], dport: "53", target: REJECT }
```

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

`firewall.custom_redirects` renders DNAT `config redirect` entries (public WAN
port → a VLAN host), e.g. a qBittorrent peer port on the `dmz` macvlan. It needs
a public WAN IPv4 (or a public VPS/WireGuard tunnel); a CGNAT WAN has no
inbound IPv4. For IPv6, add a `firewall.custom_rules` entry with
`src: wan`, `dest: dmz`, `dport: <peer port>`, `family: ipv6` instead.

```yaml
firewall:
  custom_redirects:
    - { sid: qbt_bt, name: QBT-BT, src: wan, src_dport: "51413", dest: dmz, dest_ip: "10.0.70.87", dest_port: "51413", proto: [tcp, udp], family: ipv4 }
```

`src_dport` is the public port and `dest_port` is the port the host actually
listens on; they may differ. The matching `custom_rules` entry must allow the
translated `dest_port`, because the forward chain sees the packet after DNAT.

When `network.ipv6.enabled` is false, IPv6 filtering is disabled entirely. When
openNDS manages a captive-portal zone, that zone is authorised by openNDS
(nftables fwmark) instead of an fw4 forwarding, so the custom list only needs the
portal/DNS/DHCP input rules (see [services.md](services.md)).
