#!/usr/bin/env python3
# 2026//ddftwb
"""Remove recognisable AutoVPN rules without deleting unrelated host NAT."""
import shlex
import subprocess
import sys

POOLS = {"10.8.0.0/24", "10.66.66.0/24", "10.10.10.0/24"}
UDP_PORTS = {"443", "500", "1194", "2005", "4500", "5300", "5667", "7300",
             "8443", "9443", "16491", "16492", "16493", "36712", "51820"}


def value(args, key):
    try:
        return args[args.index(key) + 1]
    except (ValueError, IndexError):
        return None


def managed_rule(table, args):
    if len(args) < 2 or args[0] != "-A":
        return False
    chain = args[1]
    jump = value(args, "-j")
    source, dest = value(args, "-s"), value(args, "-d")
    if value(args, "--comment") == "autovpn-torrent-block":
        return table == "filter" and chain in {"FORWARD", "OUTPUT"}
    if table == "filter":
        if chain == "OUTPUT" and jump == "VPNACCT":
            return True
        if chain != "FORWARD" or jump != "ACCEPT":
            return False
        return (value(args, "-i") == "wg0" or value(args, "-o") == "wg0"
                or source == "10.8.0.0/24" or dest == "10.8.0.0/24"
                or ((source == "10.10.10.0/24" or dest == "10.10.10.0/24")
                    and value(args, "--pol") == "ipsec"))
    if table == "mangle":
        return (chain == "FORWARD" and jump == "TCPMSS" and source == "10.10.10.0/24"
                and value(args, "--pol") == "ipsec" and value(args, "--set-mss") == "1360")
    if table != "nat":
        return False
    if chain == "POSTROUTING":
        return jump == "MASQUERADE" and source in POOLS
    if chain != "PREROUTING" or value(args, "-p") != "udp":
        return False
    port = value(args, "--dport")
    if jump == "ACCEPT":
        # Our direct-port rules have no source/destination restrictions.
        return port in UDP_PORTS and not source and not dest
    if jump == "REDIRECT":
        return ((port == "53" and value(args, "--to-ports") == "5300")
                or (port == "6000:19999" and value(args, "--to-ports") == "5667"))
    if jump == "DNAT":
        # UDP Custom's own catch-all; preserve DNAT for other destinations.
        return (port in {"1:65535", "7301:65535"}
                and value(args, "--to-destination") in {"127.0.0.1:36712", ":36712"})
    return False


def main():
    for table in ("nat", "mangle", "filter"):
        result = subprocess.run(["iptables", "-w", "5", "-t", table, "-S"],
                                check=True, capture_output=True, text=True)
        for line in result.stdout.splitlines():
            args = shlex.split(line)
            if managed_rule(table, args):
                subprocess.run(["iptables", "-w", "5", "-t", table, "-D", *args[1:]], check=True)
    # The chain may never have existed on servers without SSH accounting.
    if subprocess.run(["iptables", "-w", "5", "-S", "VPNACCT"],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
        subprocess.run(["iptables", "-w", "5", "-F", "VPNACCT"], check=True)
        subprocess.run(["iptables", "-w", "5", "-X", "VPNACCT"], check=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        print("ERROR: firewall cleanup incomplete: " + str(exc), file=sys.stderr)
        sys.exit(1)
