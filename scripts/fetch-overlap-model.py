"""Install the pinned, digest-verified two-speaker model at build time."""

import hashlib
import os
from pathlib import Path
import shutil
import sys
import tempfile
import urllib.request

NAME = "mossformer2_ss_16k.onnx"
SOURCE = ("https://huggingface.co/iazShadow/mossformer2-ss-16k-onnx/resolve/"
          "291614c7539242b840e9662f18f8b2d551255461/" + NAME)
DIGEST = "4eee2e8b4bbff1f2af598755a9743b177f5852743abf3b7c0e807948df59e7ff"


def verified(path):
    digest = hashlib.sha256()
    if not path.is_file():
        return False
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest() == DIGEST


def install(target):
    if verified(target):
        return
    cached = Path(__file__).resolve().parents[1] / "voice_engine" / "models" / NAME
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as temp:
        staging = Path(temp.name)
    try:
        source = cached.open("rb") if cached != target and verified(cached) else urllib.request.urlopen(SOURCE, timeout=90)
        with source, staging.open("wb") as dest:
            shutil.copyfileobj(source, dest, length=1024 * 1024)
        if not verified(staging):
            raise ValueError("Overlap model SHA-256 mismatch")
        staging.chmod(0o644)
        os.replace(staging, target)
    finally:
        if staging.exists():
            staging.unlink()


if __name__ == "__main__":
    install(Path(sys.argv[1]).resolve())
