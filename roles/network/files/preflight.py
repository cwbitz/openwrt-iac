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


def main():
    ensure_ethernet_session(client_mac())

    mode = os.environ.get("OWRT_MODE", "router")
    sw_mode = switch_mode()
    ports = ethernet_ports()
    if len(ports) <= 1:
        fail("single-arm routers (one ethernet port) are not supported.")
    if sw_mode == "swconfig":
        fail("legacy swconfig switch mode is not supported.")

    board = read_board()
    network = board.get("network", {})
    wan_device = os.environ.get("OWRT_WAN_DEVICE", "").strip()
    explicit_lan = os.environ.get("OWRT_LAN_PORTS", "").strip()
    lan_ports = []
    trunk_port = ""
    lan_access_port = ""
    blackhole_ports = []

    if sw_mode == "dsa":
        if not wan_device:
            wan_device = str(network.get("wan", {}).get("device", ""))
        if explicit_lan:
            lan_ports = explicit_lan.split()
        else:
            lan_ports = sorted_ports([str(port) for port in network.get("lan", {}).get("ports", [])])
        if lan_ports:
            trunk_port = lan_ports[0]
            lan_access_port = lan_ports[1] if len(lan_ports) > 1 else ""
            blackhole_ports = lan_ports[2:]
    else:
        if not wan_device:
            wan_device = str(network.get("wan", {}).get("device", ""))
        if explicit_lan:
            lan_ports = explicit_lan.split()
        else:
            device = str(network.get("lan", {}).get("device", ""))
            lan_ports = device.split() if device else []
        trunk_port = lan_ports[0] if lan_ports else ""

    if not wan_device:
        fail("could not determine the WAN device from /etc/board.json.")
    if not trunk_port:
        fail("could not determine the LAN trunk port from /etc/board.json.")

    if mode == "ap":
        filtered = [port for port in lan_ports if port != wan_device]
        lan_ports = [wan_device] + filtered
        trunk_port = lan_ports[0]
        lan_access_port = lan_ports[1] if len(lan_ports) > 1 else ""
        blackhole_ports = lan_ports[2:]
        wan_device = ""

    print(json.dumps({
        "mode": mode,
        "switch_mode": sw_mode,
        "wan_device": wan_device,
        "lan_ports": " ".join(lan_ports),
        "trunk_port": trunk_port,
        "lan_access_port": lan_access_port,
        "blackhole_ports": " ".join(blackhole_ports),
    }))


if __name__ == "__main__":
    main()
