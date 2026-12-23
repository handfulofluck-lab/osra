"""Print the overrides that run this evaluation in a one-off task from an image that does not contain it.

The image staging serves was built before these files existed, and building another one would change what is measured.
So the runner and the fixtures travel in the command. This starts nothing.

    python -m eval.preview_redaction.pack --container NAME --image sha256:... --setup setup.sh

`setup.sh` is the step that writes the engine's serving file and checks it. It is private: keep it, and what this
prints, out of the public repository.
"""

from __future__ import annotations

import argparse
import base64
import json
import shlex
import zlib
from pathlib import Path

from eval.preview_redaction.run import SETS, checked_digest

# The platform's limit for everything in `overrides`, with the JSON characters around it.
MAX_CHARS = 8192

BOOT = (
    "import base64,json,os,subprocess,sys,tempfile,zlib;"
    "d=tempfile.mkdtemp();"
    "[open(os.path.join(d,n),'w',encoding='utf-8',newline='').write(t) "
    "for n,t in json.loads(zlib.decompress(base64.b85decode('%s'))).items()];"
    "os.environ['PYTHONPATH']=os.getcwd();"
    "sys.exit(subprocess.call([sys.executable,os.path.join(d,'run.py'),'--engine-settings','--set','%s','--image','%s']))"
)


def runner(image: str, name: str = "pairs") -> list[str]:
    here = Path(__file__).parent
    files = {f: (here / f).read_bytes().replace(b"\r\n", b"\n").decode("utf-8") for f in ("run.py", SETS[name][0])}
    packed = base64.b85encode(zlib.compress(json.dumps(files, ensure_ascii=False).encode("utf-8"), 9)).decode("ascii")
    return ["python", "-c", BOOT % (packed, name, checked_digest(image))]


def overrides(container: str, image: str, setup: str, name: str = "pairs") -> str:
    """The complete `overrides` value, measured as it will be sent."""
    if not setup.strip():
        raise SystemExit("the setup step is empty; the engine writes its serving file at start")
    # One string, because the image's entry point is already `sh -c`. With ["sh", "-ec", script] it started an empty
    # shell, scored nothing and ended with 0. set -e: a setup step that fails ends the task before the runner starts.
    script = "set -e\n" + setup.replace("\r\n", "\n").rstrip() + "\nexec " + shlex.join(runner(image, name))
    out = json.dumps({"containerOverrides": [{"name": container, "command": [script]}]})
    if len(out) > MAX_CHARS:
        raise SystemExit(f"the overrides have {len(out)} characters; the platform takes {MAX_CHARS}")
    return out


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--container", required=True)
    parser.add_argument("--image", required=True)
    parser.add_argument("--set", choices=sorted(SETS), default="pairs")
    parser.add_argument("--setup", type=Path, required=True)
    args = parser.parse_args()
    print(overrides(args.container, args.image, args.setup.read_text(encoding="utf-8"), args.set))
