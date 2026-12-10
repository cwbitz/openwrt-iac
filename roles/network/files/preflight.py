#!/usr/bin/python3
"""Read-only network topology probe for OpenWrt devices."""

import glob
import json
import os
import re
import subprocess
import sys


def fail(message):
    print(f"ERROR: {message}", file=sys.stderr)
    sys.exit(1)


def run(argv):
    return subprocess.run(argv, capture_output=True, text=True, check=False)


def client_mac():
    connection = os.environ.get("SSH_CONNECTION", "").split()
    if not connection:
        fail("SSH_CONNECTION is not set; run this role over SSH.")
    address = connection[0]
    result = run(["ip", "neigh", "show", address])
    mac = ""
    for line in result.stdout.splitlines():
        fields = line.split()
        if "lladdr" in fields:
            mac = fields[fields.index("lladdr") + 1]
            break
    if not mac:
        run(["ping", "-c1", "-W1", address])
        result = run(["ip", "neigh", "show", address])
        for line in result.stdout.splitlines():
            fields = line.split()
            if "lladdr" in fields:
                mac = fields[fields.index("lladdr") + 1]
                break
    return mac


def ensure_ethernet_session(mac):
    if not mac or run(["sh", "-c", "command -v iw"]).returncode != 0:
        return
    for path in glob.glob("/sys/class/net/*"):
        iface = os.path.basename(path)
        if run(["iw", "dev", iface, "info"]).returncode != 0:
            continue
        stations = run(["iw", "dev", iface, "station", "dump"]).stdout.lower()
        if mac.lower() in stations:
            fail(f"SSH is over Wi-Fi ({iface}). Connect via Ethernet and re-run.")
        clients = run(["ubus", "call", f"hostapd.{iface}", "get_clients"]).stdout.lower()
        if mac.lower() in clients:
            fail(f"SSH is over Wi-Fi ({iface}). Connect via Ethernet and re-run.")


def switch_mode():
    if glob.glob("/sys/class/net/*/dsa"):
        return "dsa"
    if os.path.isdir("/sys/class/net/switch0") or glob.glob("/sys/class/net/*/swconfig"):
        return "swconfig"
    return "none"


def ethernet_ports():
    ports = []
    for path in glob.glob("/sys/class/net/*"):
        iface = os.path.basename(path)
        realpath = os.path.realpath(path)
        if "/devices/virtual/" in realpath:
            continue
        uevent = os.path.join(path, "uevent")
        if os.path.isfile(uevent):
            with open(uevent, encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if line.startswith("DEVTYPE="):
                        if line.split("=", 1)[1].strip().startswith("wlan"):
                            iface = ""
                        break
        if iface:
            ports.append(iface)
    return ports


def sorted_ports(ports):
    def key(name):
        match = re.search(r"(\d+)$", name)
        return (int(match.group(1)) if match else 0, name)

    return sorted(ports, key=key)


def read_board():
    try:
        with open("/etc/board.json", encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError) as error:
        fail(f"cannot read /etc/board.json: {error}")


def ap_topology(wan_device, lan_ports, access_ports=None):
    """Resolve an AP bridge layout: one trunk, per-VLAN access ports, the rest parked."""
    mappings = access_ports or []
    all_ports = []
    for port in [wan_device, *lan_ports]:
        if port and port not in all_ports:
            all_ports.append(port)
    trunk_port = wan_device
    if not trunk_port:
        raise ValueError("could not determine the AP uplink port from /etc/board.json.")
    if trunk_port not in all_ports:
        raise ValueError(f"AP uplink port {trunk_port} is not an Ethernet port on this device.")
    access_by_vlan = {}
    access_list = []
    for entry in mappings:
        vlan = str(entry.get("vlan", "")).strip()
        port = str(entry.get("port", "")).strip()
        if not vlan or not port:
            raise ValueError("every AP access entry needs a vlan and a port.")
        if port not in all_ports:
            raise ValueError(f"AP access port {port} is not an Ethernet port on this device.")
        if port == trunk_port or port in access_list:
            raise ValueError(f"AP access port {port} is already assigned.")
        access_by_vlan.setdefault(vlan, []).append(port)
        access_list.append(port)
    parked = [port for port in all_ports if port != trunk_port and port not in access_list]
    access_list = sorted_ports(access_list)
    access_by_vlan = {vlan: sorted_ports(ports) for vlan, ports in access_by_vlan.items()}
    return {
        "lan_ports": [trunk_port] + access_list + parked,
        "trunk_port": trunk_port,
        "trunk_native": "",
        "access_ports": access_by_vlan,
        "blackhole_ports": parked,
    }


PORT_ROLES = ("wan", "trunk", "access", "parked")
PORT_KEYS = {"port", "role", "vlan", "native"}
PORT_PATTERN = re.compile(r"^[A-Za-z0-9_.:-]+$")
VLAN_NAME_PATTERN = re.compile(r"^[a-z][a-z0-9_]*$")


def parse_ports(raw):
    """Parse the declared network.devices.ports list passed through the environment."""
    text = (raw or "").strip()
    if not text:
        return []
    try:
        entries = json.loads(text)
    except ValueError as error:
        fail(f"NETWORK_PORTS is not valid JSON: {error}")
    if not isinstance(entries, list):
        fail("NETWORK_PORTS must be a JSON list of {port, role, vlan, native} mappings.")
    return entries


def declared_topology(entries, mode, board_ports, board_wan, physical):
    """Resolve the bridge layout declared through network.devices.ports."""
    wan = ""
    trunk = ""
    trunk_native = ""
    access = {}
    parked = []
    seen = {}
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("every network.devices.ports entry must be a mapping.")
        port = str(entry.get("port", "")).strip()
        role = str(entry.get("role", "")).strip()
        vlan = str(entry.get("vlan", "")).strip()
        if not port or not PORT_PATTERN.match(port):
            raise ValueError(f"network.devices.ports has an invalid port {port!r}.")
        unknown = sorted(set(entry) - PORT_KEYS)
        if unknown:
            raise ValueError(
                f"network.devices.ports entry {port} has unknown keys: {', '.join(unknown)}."
            )
        if port in seen:
            raise ValueError(f"network.devices.ports lists {port} more than once.")
        seen[port] = role
        if role not in PORT_ROLES:
            raise ValueError(
                f"network.devices.ports role {role!r} on {port} must be one of {', '.join(PORT_ROLES)}."
            )
        native = str(entry.get("native", "")).strip()
        if native and role != "trunk":
            raise ValueError(
                f"network.devices.ports native {native!r} on {port} is only valid on role: trunk."
            )
        if native and not VLAN_NAME_PATTERN.match(native):
            raise ValueError(f"network.devices.ports native {native!r} on {port} is not a VLAN name.")
        if role == "wan":
            if mode == "ap":
                raise ValueError("an AP has no WAN port; declare its uplink as role: trunk.")
            if wan:
                raise ValueError("network.devices.ports declares more than one wan port.")
            wan = port
        elif role == "trunk":
            if trunk:
                raise ValueError("network.devices.ports declares more than one trunk port.")
            if vlan:
                raise ValueError(f"trunk port {port} must not carry a vlan.")
            trunk = port
            trunk_native = native
        elif role == "access":
            if not vlan:
                raise ValueError(f"access port {port} needs a vlan.")
            access.setdefault(vlan, []).append(port)
        else:
            if vlan:
                raise ValueError(f"parked port {port} must not carry a vlan.")
            parked.append(port)
    if not trunk:
        raise ValueError("network.devices.ports needs exactly one role: trunk port.")
    known = set(physical) | set(board_ports)
    for port in seen:
        if port not in known:
            raise ValueError(f"network.devices.ports port {port} is not an Ethernet port on this device.")
    for port in board_ports:
        if port in seen or port == wan:
            continue
        parked.append(port)
    access_list = sorted_ports([port for ports in access.values() for port in ports])
    parked = sorted_ports(list(dict.fromkeys(parked)))
    return {
        "wan_device": wan,
        "lan_ports": [trunk] + access_list + parked,
        "trunk_port": trunk,
        "trunk_native": trunk_native,
        "access_ports": {vlan: sorted_ports(ports) for vlan, ports in access.items()},
        "blackhole_ports": parked,
    }


def main():
    ensure_ethernet_session(client_mac())

    mode = os.environ.get("NETWORK_MODE", "router")
    sw_mode = switch_mode()
    ports = ethernet_ports()
    if len(ports) <= 1:
        fail("single-arm routers (one ethernet port) are not supported.")
    if sw_mode == "swconfig":
        fail("legacy swconfig switch mode is not supported.")

    board = read_board()
    network = board.get("network", {})
    board_wan = str(network.get("wan", {}).get("device", ""))
    board_lan = sorted_ports([str(port) for port in network.get("lan", {}).get("ports", [])])
    if not board_lan:
        device = str(network.get("lan", {}).get("device", ""))
        board_lan = device.split() if device else []
    board_ports = []
    for port in [board_wan, *board_lan]:
        if port and port not in board_ports:
            board_ports.append(port)

    entries = parse_ports(os.environ.get("NETWORK_PORTS", ""))
    trunk_native = ""
    if entries:
        try:
            topology = declared_topology(entries, mode, board_ports, board_wan, ports)
        except ValueError as error:
            fail(str(error))
        lan_ports = topology["lan_ports"]
        trunk_port = topology["trunk_port"]
        trunk_native = topology["trunk_native"]
        access_port_map = topology["access_ports"]
        blackhole_ports = topology["blackhole_ports"]
        wan_device = "" if mode == "ap" else (topology["wan_device"] or board_wan)
    elif mode == "ap":
        if not board_wan:
            fail("could not determine the WAN device from /etc/board.json.")
        try:
            topology = ap_topology(board_wan, board_lan)
        except ValueError as error:
            fail(str(error))
        lan_ports = topology["lan_ports"]
        trunk_port = topology["trunk_port"]
        trunk_native = topology["trunk_native"]
        access_port_map = topology["access_ports"]
        blackhole_ports = topology["blackhole_ports"]
        wan_device = ""
    else:
        if not board_wan:
            fail("could not determine the WAN device from /etc/board.json.")
        if not board_lan:
            fail("could not determine the LAN trunk port from /etc/board.json.")
        wan_device = board_wan
        lan_ports = board_lan
        trunk_port = board_lan[0]
        access_port_map = {}
        blackhole_ports = board_lan[2:]

    print(json.dumps({
        "mode": mode,
        "switch_mode": sw_mode,
        "wan_device": wan_device,
        "lan_ports": " ".join(lan_ports),
        "trunk_port": trunk_port,
        "trunk_native": trunk_native,
        "access_ports": access_port_map,
        "blackhole_ports": " ".join(blackhole_ports),
    }))


if __name__ == "__main__":
    main()
