"""#1637: a seven-class checkpoint with the gambling score in a small file beside it."""

import json
import math
import struct

import pytest

import gambling_branch as gb
import own_model_service as svc

OWNER = "c" * 64
CONFIG = {"hidden_size": 4, "num_hidden_layers": 4, "id2label": dict(enumerate(svc.LABELS))}
SPEC = {"sees": "three layers", "layers": [2, 3, 4], "width": 4, "hidden": 3, "parts": 2, "model": OWNER}


def _values(shape, seed):
    return [math.sin(seed + 1.7 * i) for i in range(math.prod(shape))]


def _write(path, *, spec=None, tensors=None, metadata=True):
    """A safetensors file by hand, so these checks run without PyTorch."""
    spec = {**SPEC, **(spec or {})}
    layers = spec["layers"] if spec["sees"] == "three layers" else spec["layers"][-1:]
    shapes = gb.BranchSpec(tuple(layers), spec["width"], spec["hidden"], spec["parts"]).shapes()
    shapes = {name: shape for name, shape in {**shapes, **(tensors or {})}.items() if shape}
    header, body = {"__metadata__": {gb.SPEC_KEY: json.dumps(spec)}} if metadata else {}, b""
    for seed, (name, shape) in enumerate(shapes.items()):
        raw = struct.pack(f"<{math.prod(shape)}f", *_values(shape, seed))
        header[name] = {"dtype": "F32", "shape": shape, "data_offsets": [len(body), len(body) + len(raw)]}
        body += raw
    head = json.dumps(header).encode()
    path.write_bytes(struct.pack("<Q", len(head)) + head + body)
    return path


def test_the_description_says_what_the_branch_reads(tmp_path):
    spec = gb.read_spec(_write(tmp_path / "b"), model_sha256=OWNER, config=CONFIG)
    assert (spec.layers, spec.inputs, spec.hidden, spec.parts) == ((2, 3, 4), 24, 3, 2)
    last = _write(tmp_path / "l", spec={"sees": "last layer", "hidden": 0})
    spec = gb.read_spec(last, model_sha256=OWNER, config=CONFIG)
    assert (spec.layers, spec.inputs, spec.hidden) == ((4,), 8, 0)


@pytest.mark.parametrize("change,reason", [
    ({"spec": {"model": "d" * 64}}, "another checkpoint"),
    ({"metadata": False}, "header"),
    ({"spec": {"sees": "old head"}}, "doesn't fit the checkpoint"),
    ({"spec": {"layers": [2, 3]}}, "doesn't fit the checkpoint"),
    ({"spec": {"layers": [3, 2, 4]}}, "doesn't fit the checkpoint"),
    ({"spec": {"width": 8}}, "doesn't fit the checkpoint"),
    ({"tensors": {"extra": [1]}}, "tensors don't fit"),
    ({"tensors": {"scale": None}}, "tensors don't fit"),
    ({"tensors": {"mean": [1, 24]}}, "tensors don't fit"),
])
def test_a_branch_that_does_not_fit_is_refused(tmp_path, change, reason):
    with pytest.raises(gb.BranchError, match=reason):
        gb.read_spec(_write(tmp_path / "b", **change), model_sha256=OWNER, config=CONFIG)


def test_a_damaged_header_is_refused(tmp_path):
    for raw in (b"", struct.pack("<Q", 2**40), struct.pack("<Q", 9) + b"[1, 2, 3]", struct.pack("<Q", 50) + b"{"):
        (tmp_path / "b").write_bytes(raw)
        with pytest.raises(gb.BranchError, match="header"):
            gb.read_spec(tmp_path / "b", model_sha256=OWNER, config=CONFIG)


def _checkpoint(folder):
    for name in svc.MANIFEST_FILES:
        (folder / name).write_text(json.dumps(CONFIG) if name == "config.json" else name, encoding="utf-8")
    return svc.manifest_of(folder)


def test_an_unpinned_or_missing_branch_is_refused(tmp_path):
    # Mutant: checking only MANIFEST_FILES would load a branch file that nobody pinned.
    six = _checkpoint(tmp_path)
    assert set(six) == set(svc.MANIFEST_FILES) and svc.verify_manifest(tmp_path, six) == six
    (tmp_path / gb.BRANCH_FILE).write_bytes(b"x")
    with pytest.raises(svc.AdapterUnavailable, match="do not match the pin"):
        svc.verify_manifest(tmp_path, six)
    seven = svc.manifest_of(tmp_path)
    assert len(seven) == 7 and svc.verify_manifest(tmp_path, seven) == seven
    (tmp_path / gb.BRANCH_FILE).unlink()
    with pytest.raises(svc.AdapterUnavailable, match="do not match the pin"):
        svc.verify_manifest(tmp_path, seven)


def test_the_loader_refuses_a_branch_that_does_not_belong_there(tmp_path):
    manifest = _checkpoint(tmp_path)
    with pytest.raises(svc.AdapterUnavailable, match="labels do not match"):  # eight classes asked, no branch, seven heads
        svc.load_hf_cpu_model("v11", tmp_path, labels=svc.LABELS_WITH_GAMBLING)
    _write(tmp_path / gb.BRANCH_FILE, spec={"model": manifest["model.safetensors"]})
    with pytest.raises(svc.AdapterUnavailable, match="serves seven classes"):
        svc.load_hf_cpu_model("v11", tmp_path)
    _write(tmp_path / gb.BRANCH_FILE)
    with pytest.raises(svc.AdapterUnavailable, match="another checkpoint"):
        svc.load_hf_cpu_model("v11", tmp_path, labels=svc.LABELS_WITH_GAMBLING)
    eight = {**CONFIG, "id2label": dict(enumerate(svc.LABELS_WITH_GAMBLING))}
    (tmp_path / "config.json").write_text(json.dumps(eight), encoding="utf-8")
    with pytest.raises(svc.AdapterUnavailable, match="labels do not match"):  # eight heads and a branch: two gambling scores
        svc.load_hf_cpu_model("v11", tmp_path, labels=svc.LABELS_WITH_GAMBLING)


@pytest.mark.parametrize("sees,hidden", [("three layers", 3), ("three layers", 0), ("last layer", 3)])
def test_the_branch_calculates_what_was_trained(tmp_path, sees, hidden):
    torch = pytest.importorskip("torch")
    pytest.importorskip("safetensors")
    path = _write(tmp_path / "b", spec={"sees": sees, "hidden": hidden})
    spec = gb.read_spec(path, model_sha256=OWNER, config=CONFIG)
    torch.manual_seed(1)
    states, mask = [torch.randn(2, 5, 4) for _ in range(5)], torch.tensor([[1, 1, 1, 1, 1], [1, 1, 1, 0, 0]])
    scores = gb.load_branch(path, spec)(states, mask)
    # The same by hand, one number at a time.
    shapes = spec.shapes()
    w = {name: torch.tensor(_values(shape, i)).reshape(shape).double() for i, (name, shape) in enumerate(shapes.items())}
    for row, length in enumerate((5, 3)):
        x = []
        for layer in spec.layers:
            x += states[layer][row, 0].tolist()
            x += [sum(states[layer][row, t, c].item() for t in range(length)) / length for c in range(4)]
        total = 0.0
        for part in range(2):
            z = [(v - w["mean"][part, i].item()) * w["scale"][part, i].item() for i, v in enumerate(x)]
            first, bias = w[f"nets.{part}.1.weight"], w[f"nets.{part}.1.bias"]
            z = [sum(a * b for a, b in zip(line.tolist(), z)) + c for line, c in zip(first, bias.tolist())]
            if hidden:
                z = [v * 0.5 * (1 + math.erf(v / math.sqrt(2))) for v in z]
                z = [sum(a * b for a, b in zip(w[f"nets.{part}.4.weight"][0].tolist(), z)) + w[f"nets.{part}.4.bias"].item()]
            total += z[0]
        assert scores[row] == pytest.approx(1 / (1 + math.exp(-total / 2)), abs=2e-3)


def test_the_seven_scores_stay_equal_and_gambling_comes_last(tmp_path, monkeypatch):
    torch = pytest.importorskip("torch")
    transformers = pytest.importorskip("transformers")
    config = transformers.XLMRobertaConfig(
        vocab_size=40, hidden_size=4, num_hidden_layers=4, num_attention_heads=2, intermediate_size=8,
        id2label=dict(enumerate(svc.LABELS)), label2id={label: i for i, label in enumerate(svc.LABELS)})
    torch.manual_seed(2)
    transformers.XLMRobertaForSequenceClassification(config).save_pretrained(tmp_path)
    for name in svc.MANIFEST_FILES:
        if not (tmp_path / name).exists():
            (tmp_path / name).write_text("{}", encoding="utf-8")

    class Tokenizer:
        pad_token_id = 1
        num_special_tokens_to_add = staticmethod(lambda pair: 2)
        build_inputs_with_special_tokens = staticmethod(lambda part: [0, *part, 2])

        def __call__(self, text, **_):
            return {"input_ids": [5 + len(word) for word in text.split()]}

    monkeypatch.setattr(transformers.AutoTokenizer, "from_pretrained", lambda *_a, **_k: Tokenizer())
    texts = ("one two three", "a " * 300 + "\nblackjack tonight")
    plain = [svc.load_hf_cpu_model("v11", tmp_path).scorer(text) for text in texts]
    _write(tmp_path / gb.BRANCH_FILE, spec={"model": svc.sha256_file(tmp_path / "model.safetensors")})
    eight = svc.load_hf_cpu_model("v11", tmp_path, labels=svc.LABELS_WITH_GAMBLING)
    for text, old in zip(texts, plain):
        new = eight.scorer(text)
        assert tuple(new) == svc.LABELS_WITH_GAMBLING and 0 < new["gambling"] < 1
        assert {label: new[label] for label in svc.LABELS} == dict(old)
