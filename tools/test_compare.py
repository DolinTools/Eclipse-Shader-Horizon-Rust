"""Numerical checks for the optional comparison tool."""
import unittest

try:
    import numpy as np
    import compare
except ModuleNotFoundError as error:
    if error.name not in {"scipy", "PIL", "numpy"}:
        raise
    compare = None


@unittest.skipIf(compare is None, "Install Pillow, NumPy and SciPy for image comparison")
class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.black = np.zeros((181, 241, 3), dtype=np.uint8)

    def test_identical_odd_dimensions(self):
        image = np.random.default_rng(0).integers(256, size=self.black.shape, dtype=np.uint8)
        scores = compare.measure(image, image.copy())
        self.assertEqual(scores["rgb_mae"], 0.0)
        self.assertAlmostEqual(scores["ssim"], 1.0, places=9)
        self.assertAlmostEqual(scores["ms_ssim"], 1.0, places=9)

    def test_uniform_black_and_white(self):
        scores = compare.measure(self.black, self.black + 255)
        self.assertEqual(scores["rgb_mae"], 255.0)
        self.assertEqual(scores["rgb_nmae"], 1.0)
        light = 0.0001 / 1.0001
        self.assertAlmostEqual(scores["ssim"], light, places=9)
        self.assertAlmostEqual(scores["ms_ssim"], light ** compare.MS_WEIGHTS[-1], places=9)

    def test_symmetry_and_one_pixel_shift(self):
        a = self.black.copy()
        a[:, 60:160] = 210
        b = np.roll(a, 1, axis=1)
        scores = compare.measure(a, b)
        self.assertEqual(scores, compare.measure(b, a))
        self.assertAlmostEqual(scores["rgb_mae"], 420.0 / a.shape[1])
        self.assertLess(scores["ssim"], 1.0)
        self.assertLess(scores["ms_ssim"], 1.0)

    def test_reject_incompatible_inputs(self):
        a = self.black
        with self.assertRaises(ValueError):
            compare.measure(a, a[1:])
        with self.assertRaises(ValueError):
            compare.measure(a[:160], a[:160])
        with self.assertRaises(ValueError):
            compare.measure(a[:, :, 0], a[:, :, 0])
