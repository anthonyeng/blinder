"""Pick where the models run: NVIDIA GPU (cuda), Apple GPU (mps) or CPU."""

from __future__ import annotations


def pick_device(preference: str = "auto") -> str:
    import torch

    if preference != "auto":
        return preference
    if torch.cuda.is_available():
        return "cuda"
    if torch.backends.mps.is_available():
        return "mps"
    return "cpu"
