"""Build dist/rootrunner-agent-x86_64-linux and its SHA-256. Needs Docker with BuildKit."""
import argparse
import hashlib
from pathlib import Path
import subprocess as sp
import tomllib

ROOT = Path(__file__).resolve().parents[2]
NAME = "rootrunner-agent-x86_64-linux"

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--no-cache", action="store_true", help="rebuild everything, to compare the hash")
options = parser.parse_args()

dist = ROOT / "dist"
sp.run(["docker", "build", "--target", "package", "--output", f"type=local,dest={dist}",
        "--build-context", f"terminal-src={ROOT / 'terminal'}",
        "--build-context", f"files-src={ROOT / 'files'}",
        *(["--no-cache-filter", "musl"] if options.no_cache else []),
        "-f", ROOT / "core/linux/package.Dockerfile", ROOT / "core"], check=True)
data = (dist / NAME).read_bytes()
digest = hashlib.sha256(data).hexdigest()
(dist / f"{NAME}.sha256").write_text(f"{digest}  {NAME}\n", newline="\n")
version = tomllib.loads((ROOT / "core/Cargo.toml").read_text(encoding="utf-8"))["package"]["version"]
print(f"{dist / NAME}, {len(data) / 1024 / 1024:.1f} MiB")
print(f'For RELEASES in core/src/ssh/install.rs:\n    ("{version}", "{digest}"),')
