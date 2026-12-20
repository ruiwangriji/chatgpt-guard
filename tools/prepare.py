#!/usr/bin/env python3
"""Generate a minimal emergency IPv4 ruleset and the installation file list."""
import hashlib
import ipaddress
from pathlib import Path
root = Path(__file__).resolve().parent.parent
share = root / "files/usr/share/chatgpt-guard"
addresses = set()
for row in (share / "targets.txt").read_text().splitlines():
    if row and not row.startswith("#"):
        addresses.update(ipaddress.IPv4Address(x) for x in row.split()[1:] if ":" not in x)
assert len(addresses) >= 6
lines = ["table inet chatgpt_guard", "delete table inet chatgpt_guard", "table inet chatgpt_guard {",
         " set web4 { type ipv4_addr; elements = { " + ", ".join(map(str,sorted(addresses))) + " } }",
         " set learn4 { type ipv4_addr; flags timeout; timeout 3d; size 4096; }",
         " set learn6 { type ipv6_addr; flags timeout; timeout 3d; size 4096; }"]
for hook, priority in (("forward",-21),("postrouting",1)):
    lines += [" chain emergency_" + hook + " {", f"  type filter hook {hook} priority {priority}; policy accept;",
              '  oifname "lo" return', "  ip daddr @web4 meta l4proto { tcp, udp } th dport { 80, 443 } drop", " }"]
(share/"fallback.nft").write_text("\n".join(lines)+"\n}\n")
payload=[]
for path in sorted((root/"files").rglob("*")):
    if not path.is_file() or path.name.startswith("."):
        continue
    assert not path.is_symlink()
    rel = path.relative_to(root).as_posix()
    assert not any(c.isspace() for c in rel)
    payload.append(hashlib.sha256(path.read_bytes()).hexdigest()+"  "+rel)
(root/"payload.sha256").write_text("\n".join(payload)+"\n")
