"""Compare pairs of same-size, unmodified PNG captures without registration.

Usage: python tools/compare.py PATH_TO_REFERENCE PATH_TO_CANDIDATE [SCENE ...]
Requires NumPy, Pillow and SciPy 1.10+. Each directory should hold SCENE.png files.
RGB MAE is measured in code values (0..255). SSIM and MS-SSIM use Rec. 709
luma. Treat the scores as scene measurements, not estimates of feature coverage.
"""

from argparse import ArgumentParser
import json
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter

MS_WEIGHTS = (0.0448, 0.2856, 0.3001, 0.2363, 0.1333)


def load(path):
    with Image.open(path) as image:
        return np.array(image.convert("RGB"), dtype=np.float32)


def ssim_level(x, y):
    # 11 x 11 Gaussian, sigma 1.5, population covariance, valid region.
    def window(a):
        return gaussian_filter(a, sigma=1.5, radius=5)[5:-5, 5:-5]

    ax, ay = window(x), window(y)
    var_x = np.maximum(0.0, window(x * x) - ax * ax)
    var_y = np.maximum(0.0, window(y * y) - ay * ay)
    cov = window(x * y) - ax * ay
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    light = (2 * ax * ay + c1) / (ax * ax + ay * ay + c1)
    structure = (2 * cov + c2) / (var_x + var_y + c2)
    return float(np.mean(light * structure)), float(np.mean(structure))


def half(image):
    h, w = image.shape
    if h % 2 or w % 2:
        image = np.pad(image, ((0, h % 2), (0, w % 2)), mode="symmetric")
    return image.reshape((h + 1) // 2, 2, (w + 1) // 2, 2).mean(axis=(1, 3))


def measure(reference, candidate):
    if reference.shape != candidate.shape:
        raise ValueError(f"Resolution mismatch: {reference.shape} versus {candidate.shape}")
    if reference.ndim != 3 or reference.shape[2] != 3:
        raise ValueError("Expected two RGB images")
    if min(reference.shape[:2]) < 161:
        raise ValueError("Five scales require captures at least 161 pixels on each side")
    diff = np.subtract(reference, candidate, dtype=np.float32)
    rgb_mae = float(np.abs(diff, out=diff).mean(dtype=np.float64))
    del diff
    # SSIM uses differences of second moments. Evaluate those in double
    # precision so almost uniform regions give a stable variance.
    luma = np.array((0.2126, 0.7152, 0.0722), dtype=np.float64)
    a, b = reference @ luma, candidate @ luma
    product = 1.0
    for level, weight in enumerate(MS_WEIGHTS):
        score, cs = ssim_level(a, b)
        if level == 0:
            ssim = score
        last = level == len(MS_WEIGHTS) - 1
        product *= max(0.0, score if last else cs) ** weight
        if not last:
            a, b = half(a), half(b)
    return {"rgb_mae": rgb_mae, "ssim": ssim, "ms_ssim": product,
            "rgb_nmae": rgb_mae / 255.0}


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("scenes", nargs="*")
    parser.add_argument("--ref-prefix", default="")
    parser.add_argument("--prefix", default="")
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    names = args.scenes or sorted(
        p.stem.removeprefix(args.ref_prefix)
        for p in args.reference.glob("*.png") if p.stem.startswith(args.ref_prefix)
    )
    if not names or len(set(names)) != len(names):
        parser.error("Expected at least one pair and unique scene names")
    results = {}
    for name in names:
        a = load(args.reference / f"{args.ref_prefix}{name}.png")
        b = load(args.candidate / f"{args.prefix}{name}.png")
        results[name] = measure(a, b)
    mean = {k: sum(row[k] for row in results.values()) / len(results)
            for k in next(iter(results.values()))}
    if args.json:
        args.json.write_text(
            json.dumps({"scenes": results, "mean": mean}, indent=2) + "\n", encoding="utf-8"
        )
    print(f"{'Scene':18} {'RGB MAE':>9} {'SSIM':>9} {'MS-SSIM':>9}")
    for name, row in list(results.items()) + [("Mean", mean)]:
        print(f"{name:18} {row['rgb_mae']:9.4f} {row['ssim']:9.5f} {row['ms_ssim']:9.5f}")


if __name__ == "__main__":
    main()
