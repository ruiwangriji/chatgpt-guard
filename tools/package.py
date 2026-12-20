#!/usr/bin/env python3
"""Build only the installable files. Do not embed machine-specific metadata."""
from pathlib import Path
import gzip, hashlib, tarfile, re, io

root = Path(__file__).resolve().parent.parent
version = re.search(r'local version = "([0-9.]+)"', (root / "files/usr/libexec/chatgpt-guard/guard.lua").read_text())[1]
out = root / "dist"
out.mkdir(exist_ok=True)
archive = out / f"chatgpt-guard-{version}.tar.gz"
paths = ["install.sh", "payload.sha256", "LICENSE", "LICENSE-ICONS"]
for line in (root/"payload.sha256").read_text().splitlines():
    expect, path = line.split()
    assert path.startswith('files/') and '..' not in path and not (root/path).is_symlink()
    assert hashlib.sha256((root/path).read_bytes()).hexdigest() == expect, path
    paths.append(path)
with archive.open("wb") as target, gzip.GzipFile(filename="",fileobj=target,mode="wb",mtime=0) as z:
    with tarfile.open(mode="w",fileobj=z,format=tarfile.USTAR_FORMAT) as tar:
        for path in paths:
            content = (root/path).read_bytes()
            info = tarfile.TarInfo(path)
            info.size = len(content)
            info.mode = 0o755 if (root/path).stat().st_mode & 0o111 else 0o644
            tar.addfile(info,io.BytesIO(content))
digest=hashlib.sha256(archive.read_bytes()).hexdigest()
(out/"SHA256SUMS").write_text(f"{digest}  {archive.name}\n")
print(digest, archive.name)
