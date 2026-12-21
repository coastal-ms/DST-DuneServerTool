"""Forward one on-link Windows PC's public-address traffic to NextGen."""
import ipaddress
import json
import subprocess
import sys

from user_ini import atomic_write


def apply(profile, client_address, partitions):
    try:
        client = ipaddress.IPv4Address(client_address)
    except (TypeError, ValueError):
        raise ValueError("The Windows LAN address is invalid.") from None
    guest = profile["address"]
    if not isinstance(client_address, str) or client.is_loopback or client.is_multicast or str(client) == guest:
        raise ValueError("Choose a Windows PC on the guest's LAN.")
    try:
        route = json.loads(subprocess.run(["ip", "-j", "route", "get", str(client)],
                                          capture_output=True, text=True, check=True, timeout=3).stdout)[0]
        if route.get("gateway") or route.get("prefsrc") != guest or route.get("dev") == "lo":
            raise ValueError("The Windows PC must share the NextGen guest's LAN.")
        public_address = str(ipaddress.IPv4Address(profile["publicAddress"]))
        base = profile["gamePortBase"]
        broker = 31982 if base == 7777 else base + 1002
        game_ports = f"{base + min(partitions) - 1}:{base + max(partitions) - 1}"
        chain = "NETAVARK-HOSTPORT-DNAT"
        command = ["iptables", "-w", "2", "-t", "nat"]
        published = subprocess.run([*command, "-S", chain], capture_output=True, text=True,
                                   check=True, timeout=4).stdout.splitlines()
        if not any(f" --dport {broker} " in line for line in published):
            raise ValueError("Start the NextGen game broker before applying the local route.")
        scope = ["-i", route["dev"], "-s", f"{client}/32", "-d", f"{public_address}/32",
                 "-m", "comment", "--comment", "DST NextGen Windows loopback"]
        rules = [
            [*scope, "-p", "tcp", "--dport", str(broker), "-j", chain],
            [*scope, "-p", "udp", "--dport", game_ports, "-j", "DNAT", "--to-destination", guest],
        ]
        added = []
        try:
            for rule in rules:
                if subprocess.run([*command, "-C", "PREROUTING", *rule], capture_output=True, timeout=4).returncode:
                    subprocess.run([*command, "-I", "PREROUTING", "1", *rule],
                                   capture_output=True, check=True, timeout=4)
                    added.append(rule)
        except (OSError, subprocess.SubprocessError):
            for rule in reversed(added):
                subprocess.run([*command, "-D", "PREROUTING", *rule], capture_output=True, timeout=4)
            raise
    except (IndexError, KeyError, OSError, json.JSONDecodeError, subprocess.SubprocessError):
        raise ValueError("NextGen could not prepare local game forwarding on this LAN.") from None


def clients(path):
    if not path.exists():
        return set()
    saved = json.loads(path.read_text(encoding="utf-8"))
    return {str(ipaddress.IPv4Address(address)) for address in saved}


def enable(private, profile, client_address, partitions):
    path = private / "local-loopback.json"
    saved = clients(path)
    apply(profile, client_address, partitions)
    atomic_write(path, json.dumps(sorted(saved | {client_address})))


def restore(private, profile, partitions):
    if not profile.get("publicAddress"):
        return
    try:
        for address in sorted(clients(private / "local-loopback.json")):
            try:
                apply(profile, address, partitions)
            except ValueError as error:
                print(f"Local loopback for {address}: {error}", file=sys.stderr)
    except (OSError, ValueError, TypeError):
        print("The saved local loopback configuration could not be loaded.", file=sys.stderr)
