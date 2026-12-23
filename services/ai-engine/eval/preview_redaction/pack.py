"""Print the command that runs this evaluation in a one-off task from an image that does not contain it.

The image staging serves was built before these files existed, and building another one would change what is measured.
So the runner and the fixtures travel in the command. `python -m eval.preview_redaction.pack` prints a JSON list for
the task's command override. It starts nothing.
"""

from __future__ import annotations

import base64
import json
import zlib
from pathlib import Path

# The platform refuses an override above 8,192 characters in total.
MAX_CHARS = 7600
FILES = ("run.py", "fixtures.json")

BOOT = (
    "import base64,json,os,subprocess,sys,tempfile,zlib;"
    "d=tempfile.mkdtemp();"
    "[open(os.path.join(d,n),'w',encoding='utf-8',newline='').write(t) "
    "for n,t in json.loads(zlib.decompress(base64.b85decode('%s'))).items()];"
    "os.environ['PYTHONPATH']=os.getcwd();"
    "sys.exit(subprocess.call([sys.executable,os.path.join(d,'run.py'),'--engine-settings']))"
)


def command() -> list[str]:
    here = Path(__file__).parent
    files = {name: (here / name).read_bytes().replace(b"\r\n", b"\n").decode("utf-8") for name in FILES}
    packed = base64.b85encode(zlib.compress(json.dumps(files, ensure_ascii=False).encode("utf-8"), 9)).decode("ascii")
    out = ["python", "-c", BOOT % packed]
    if len(json.dumps(out)) > MAX_CHARS:
        raise SystemExit("the packed command is too long for a task override")
    return out


if __name__ == "__main__":
    print(json.dumps(command()))
