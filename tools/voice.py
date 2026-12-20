#!/usr/bin/env python3
"""Validate a downloaded OpenAI ChatGPT voice list before a manual release."""
import sys, json, ipaddress, datetime
from pathlib import Path

j=json.loads(Path(sys.argv[1]).read_text())
stamp=j["creationTime"]
datetime.datetime.fromisoformat(stamp.replace('Z','+00:00'))
blocks=set()
for row in j["prefixes"]:
    net=ipaddress.ip_network(row["ipv4Prefix"])
    if net.version!=4 or net.prefixlen!=32 or not net.is_global:
        raise ValueError("Only public IPv4 singletons are supported")
    blocks.add(str(net.network_address))
if not 10<=len(blocks)<=4096:
    raise ValueError("Unexpected number of destinations")
print("# https://openai.com/chatgpt-voice.json",stamp)
print(*sorted(blocks),sep="\n")
