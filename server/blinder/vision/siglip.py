"""SigLIP 2 image/text embeddings for "search by meaning" (multilingual).

Images and questions are embedded into the same 768-d space. SigLIP was trained with
a sigmoid loss, so `sigmoid(cosine * scale + bias)` (scale/bias learned by the model)
is a real 0..1 "does this text match this image" probability — we use it directly
as the semantic match score in the confidence formula.
"""

from __future__ import annotations

import math
import threading
from pathlib import Path
from typing import Any

import numpy as np
import numpy.typing as npt

from blinder.vision.device import pick_device


class SiglipEmbedder:
    def __init__(self, model_name: str, device: str = "auto", cache_dir: Path | None = None) -> None:
        import torch
        from transformers import AutoModel, AutoProcessor

        self._torch = torch
        self.device = pick_device(device)
        dtype = torch.float16 if self.device in ("cuda", "mps") else torch.float32
        self.model = (
            AutoModel.from_pretrained(model_name, dtype=dtype, cache_dir=cache_dir).to(self.device).eval()
        )
        self.processor = AutoProcessor.from_pretrained(model_name, cache_dir=cache_dir)
        self.dtype = dtype
        self._lock = threading.Lock()  # one inference at a time (MPS is not thread-safe)
        self.logit_scale = float(self.model.logit_scale.exp().item())
        self.logit_bias = float(self.model.logit_bias.item())
        self.dim = len(self.embed_text("a photo"))

    def _normalize(self, features: Any) -> list[float]:
        tensor = getattr(features, "pooler_output", features)  # some versions return a model output
        tensor = tensor / tensor.norm(dim=-1, keepdim=True)  # unit length: cosine = dot product
        return [float(x) for x in tensor[0].float().cpu().numpy()]

    def embed_image(self, rgb: npt.NDArray[np.uint8]) -> list[float]:
        from PIL import Image

        inputs = self.processor(images=Image.fromarray(rgb), return_tensors="pt")
        inputs = {k: v.to(self.device) for k, v in inputs.items()}
        if "pixel_values" in inputs:
            inputs["pixel_values"] = inputs["pixel_values"].to(self.dtype)
        with self._lock, self._torch.inference_mode():
            features = self.model.get_image_features(**inputs)
        return self._normalize(features)

    def embed_text(self, text: str) -> list[float]:
        # SigLIP 2 was trained on lower-cased text padded to 64 tokens
        inputs = self.processor(
            text=[text.lower()], padding="max_length", max_length=64, truncation=True, return_tensors="pt"
        )
        inputs = {k: v.to(self.device) for k, v in inputs.items()}
        with self._lock, self._torch.inference_mode():
            features = self.model.get_text_features(**inputs)
        return self._normalize(features)

    def match_probability(self, cosine: float) -> float:
        logit = cosine * self.logit_scale + self.logit_bias
        return 1.0 / (1.0 + math.exp(-logit))
