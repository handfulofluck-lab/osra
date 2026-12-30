"""Runs inside the production image, as the last step of its build (Dockerfile, target `production`).

It has to fail when a system library is missing, or when a shell is back. No model weights, no settings.
"""

import os
import tempfile

os.environ["OSRA_DEPLOYMENT_SCOPE"] = "production"

import bz2, ctypes, lzma, ssl, uuid, zlib  # noqa: E401, F401  the modules that need a system library

import boto3  # noqa: F401
import torch
from transformers import AutoModelForSequenceClassification, AutoTokenizer, XLMRobertaConfig  # noqa: F401

import app  # noqa: F401
import production_scoring  # noqa: F401

assert os.getuid() != 0, "the image runs as root"
assert not os.path.exists("/bin/sh"), "the image has a shell"
with tempfile.NamedTemporaryFile() as file:
    file.write(b"x")

# A tiny classifier with random numbers: PyTorch really calculates.
config = XLMRobertaConfig(vocab_size=32, hidden_size=8, num_hidden_layers=1, num_attention_heads=2, intermediate_size=8, num_labels=3)
with torch.no_grad():
    scores = AutoModelForSequenceClassification.from_config(config).eval()(torch.tensor([[0, 5, 2]])).logits
assert scores.shape == (1, 3) and torch.isfinite(scores).all()
print(f"image ok: user {os.getuid()}, PyTorch {torch.__version__}")
