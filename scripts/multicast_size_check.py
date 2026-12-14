#!/usr/bin/env python3
"""Measure multicast UDP delivery by payload size across two hosts."""

import argparse
import json
import socket
import time
import uuid

MAGIC = b"MCASTSIZE1 "
DEFAULT_SIZES = "256,512,1000,1400,1472,1473,2000,4000,8000,16000,32000,65507"


def sizes_arg(value):
    try:
        sizes = [int(item) for item in value.split(",")]
        if not sizes or any(size < 128 or size > 65507 for size in sizes):
            raise ValueError
        return sizes
    except ValueError:
        raise argparse.ArgumentTypeError("sizes must be comma-separated numbers from 128 to 65507")


def message(info, size=None):
    header = MAGIC + json.dumps(info, separators=(",", ":")).encode() + b"\n"
    if size is None:
        return header
    if len(header) > size:
        raise ValueError("payload size too small for test header")
    return header + bytes(size - len(header))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("send", "receive"))
    parser.add_argument("--interface", required=True, help="IPv4 address of the network interface")
    parser.add_argument("--group", default="239.0.0.1")
    parser.add_argument("--port", type=int, default=14003, help="test port (default: 14003)")
    parser.add_argument("--sizes", type=sizes_arg, default=sizes_arg(DEFAULT_SIZES), help="UDP payload sizes in bytes")
    parser.add_argument("--count", type=int, default=10, help="datagrams per size")
    parser.add_argument("--interval", type=float, default=0.03, help="seconds between test datagrams")
    args = parser.parse_args()
    if not 1 <= args.port <= 65535 or args.count < 1 or args.interval < 0:
        parser.error("port, count or interval is out of range")

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    if args.mode == "send":
        sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(args.interface))
        sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 3)
        run = uuid.uuid4().hex[:12]
        target = (args.group, args.port)
        manifest = {"type": "start", "run": run, "sizes": args.sizes, "count": args.count}
        print(f"Sending to {args.group}:{args.port} from {args.interface}, run={run}", flush=True)
        for _ in range(3):
            sock.sendto(message(manifest), target)
            time.sleep(0.1)
        for size in args.sizes:
            print(f"Sending {args.count} datagrams of {size} bytes", flush=True)
            for sequence in range(args.count):
                info = {"type": "data", "run": run, "size": size, "seq": sequence}
                sock.sendto(message(info, size), target)
                time.sleep(args.interval)
        for _ in range(5):
            sock.sendto(message({"type": "end", "run": run}), target)
            time.sleep(0.1)
        print("Finished. Check the receiver for delivery counts.", flush=True)
        return

    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
    sock.bind(("", args.port))
    membership = socket.inet_aton(args.group) + socket.inet_aton(args.interface)
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, membership)
    sock.settimeout(1.0)
    print(f"Listening on {args.group}:{args.port} via {args.interface}; start sender now.", flush=True)
    run = None
    counts = {}
    expected = 0
    last_activity = time.monotonic()
    while True:
        try:
            packet, source = sock.recvfrom(65535)
        except socket.timeout:
            if run and time.monotonic() - last_activity > 5:
                print("No test packets for 5 seconds; reporting partial results.")
                break
            continue
        if not packet.startswith(MAGIC):
            continue
        try:
            info = json.loads(packet[len(MAGIC):].split(b"\n", 1)[0])
            if info.get("type") == "start" and run is None:
                run = info["run"]
                counts = {size: set() for size in info["sizes"]}
                expected = info["count"]
                print(f"Run {run} from {source[0]}: expecting {expected} per size", flush=True)
            if info.get("run") != run or run is None:
                continue
            last_activity = time.monotonic()
            if info.get("type") == "data":
                size, sequence = info["size"], info["seq"]
                if size in counts and len(packet) == size and 0 <= sequence < expected:
                    counts[size].add(sequence)
            elif info.get("type") == "end":
                break
        except (ValueError, KeyError, TypeError):
            continue
    print("UDP payload bytes | received/sent | loss")
    for size, sequences in counts.items():
        received = len(sequences)
        print(f"{size:17d} | {received:8d}/{expected:<4d} | {100 * (expected - received) / expected:5.1f}%")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        raise SystemExit(f"Error: {error}")
