#!/usr/bin/env python3
"""Prepare a reference input for infer_squeezenet and a host-side reference result.

Usage:
  python3 prep_input.py MODEL.onnx IMAGE.jpg OUT_INPUT.bin

Resizes the image to 224x224, applies ImageNet normalisation, writes float32 NCHW
to OUT_INPUT.bin, then runs the same model with the host onnxruntime (pip) and
prints its top-5. Compare that top-5 with the QNX output to check correctness.

Requires: pip install numpy pillow onnxruntime
"""
import sys

import numpy as np
from PIL import Image
import onnxruntime as ort

model, image, out = sys.argv[1:4]

img = Image.open(image).convert("RGB").resize((224, 224))
x = np.asarray(img, dtype=np.float32) / 255.0
mean = np.array([0.485, 0.456, 0.406], dtype=np.float32)
std = np.array([0.229, 0.224, 0.225], dtype=np.float32)
x = (x - mean) / std
x = x.transpose(2, 0, 1)[None].astype(np.float32)  # 1x3x224x224
x.tofile(out)
print(f"wrote {out}: shape {x.shape}, {x.nbytes} bytes")

sess = ort.InferenceSession(model, providers=["CPUExecutionProvider"])
name = sess.get_inputs()[0].name
scores = sess.run(None, {name: x})[0].reshape(-1)
top = np.argsort(-scores)[:5]
print("host reference top-5 (class index: score):")
for i in top:
    print(f"  {i}: {scores[i]:.5f}")
