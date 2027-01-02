"""#1637: the gambling score as a small file beside a seven-class checkpoint.

The checkpoint stays the same file, so its seven scores cannot move. `gambling-branch.safetensors` holds a few
small nets that read what the checkpoint's own layers work out; the mean of their outputs is the gambling score.
The training program (`ai-measure/gambling/gambling_branch.py` in the private repository) writes the file and
puts a description in its header: which checkpoint it belongs to, which layers it reads and its sizes. A file
that doesn't describe itself fully, or belongs to another checkpoint, is refused.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

BRANCH_FILE = "gambling-branch.safetensors"
SPEC_KEY = "osra-gambling-branch"
MAX_HEADER_BYTES = 1_000_000
# What a branch may read. Each layer gives two rows of `width` numbers: its start token, and the mean over the message.
VIEWS = ("last layer", "three layers")


class BranchError(ValueError):
    """The branch file can't be used. The message names the reason, never a path or file content."""


@dataclass(frozen=True)
class BranchSpec:
    layers: tuple[int, ...]
    width: int
    hidden: int
    parts: int

    @property
    def inputs(self) -> int:
        return 2 * self.width * len(self.layers)

    def shapes(self) -> dict[str, list[int]]:
        """Every tensor the file must hold, and no other."""
        shapes = {"mean": [self.parts, self.inputs], "scale": [self.parts, self.inputs]}
        for part in range(self.parts):
            if self.hidden:
                shapes[f"nets.{part}.1.weight"] = [self.hidden, self.inputs]
                shapes[f"nets.{part}.1.bias"] = [self.hidden]
                shapes[f"nets.{part}.4.weight"] = [1, self.hidden]
                shapes[f"nets.{part}.4.bias"] = [1]
            else:
                shapes[f"nets.{part}.1.weight"] = [1, self.inputs]
                shapes[f"nets.{part}.1.bias"] = [1]
        return shapes


def _whole(value: object, low: int, high: int) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and low <= value <= high


def read_spec(path: Path, *, model_sha256: str, config: Mapping[str, Any]) -> BranchSpec:
    """Read the file's header only and compare it with the checkpoint it lies beside."""
    try:
        with open(path, "rb") as handle:
            size = int.from_bytes(handle.read(8), "little")
            if not 2 <= size <= MAX_HEADER_BYTES:
                raise BranchError("header size")
            header = json.loads(handle.read(size).decode("utf-8"))
        raw = json.loads(header.pop("__metadata__")[SPEC_KEY])
        sees, layers, width, hidden, parts = (raw[key] for key in ("sees", "layers", "width", "hidden", "parts"))
        owner = raw["model"]
        found = {name: (entry["dtype"], entry["shape"]) for name, entry in header.items()}
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, AttributeError, KeyError, TypeError):
        raise BranchError("header") from None
    if owner != model_sha256:
        raise BranchError("made for another checkpoint")
    depth = config.get("num_hidden_layers")
    if (
        sees not in VIEWS
        or not isinstance(layers, list)
        or not layers
        or not all(_whole(layer, 1, 256) for layer in layers)
        or layers != sorted(set(layers))
        or layers[-1] != depth
        or width != config.get("hidden_size")
        or not _whole(width, 1, 8192)
        or not _whole(hidden, 0, 8192)
        or not _whole(parts, 1, 32)
    ):
        raise BranchError("description doesn't fit the checkpoint")
    spec = BranchSpec(tuple(layers if sees == "three layers" else layers[-1:]), width, hidden, parts)
    if found != {name: ("F32", shape) for name, shape in spec.shapes().items()}:
        raise BranchError("tensors don't fit the description")
    return spec


def load_branch(path: Path, spec: BranchSpec) -> Callable[[Sequence[Any], Any], list[float]]:
    """-> a function from the checkpoint's hidden states and the message mask to one score per message."""
    import torch
    from safetensors.torch import load_file

    weights = load_file(str(path))
    if not all(bool(torch.isfinite(tensor).all()) for tensor in weights.values()):
        raise BranchError("a number isn't finite")

    def score(hidden_states: Sequence[Any], mask: Any) -> list[float]:
        keep = mask[..., None].float()
        views = []
        for layer in spec.layers:  # hidden_states[0] is the word table, [n] the output of layer n
            state = hidden_states[layer].float()
            views += [state[:, 0], (state * keep).sum(1) / keep.sum(1)]
        # 16 bits and back: the training program keeps its inputs that way, so the score is the one it measured.
        seen = torch.cat(views, 1).to(torch.float16).float()
        outputs = []
        for part in range(spec.parts):
            row = (seen - weights["mean"][part]) * weights["scale"][part]
            row = torch.nn.functional.linear(row, weights[f"nets.{part}.1.weight"], weights[f"nets.{part}.1.bias"])
            if spec.hidden:
                row = torch.nn.functional.gelu(row)
                row = torch.nn.functional.linear(row, weights[f"nets.{part}.4.weight"], weights[f"nets.{part}.4.bias"])
            outputs.append(row)
        return torch.sigmoid(torch.cat(outputs, 1).mean(1)).tolist()

    return score
