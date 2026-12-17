# Testing Eclipse Horizon 0.6.0

## Fidelity compared with Iris

The reference was Eclipse 8.0.3 at [ff4b14f](https://github.com/Merlin1809/Eclipse-Shader/tree/ff4b14fac008cf7fc1d2adf89f1e5a7047d6c4c8) on Minecraft 26.1.2 with Iris 1.11.2. The candidate was the **Horizon Fidelity** profile on the stock Horizon Nightly `f1bb66f` renderer for Minecraft 26.3. Both used the same copied terrain and vanilla resources. The captures were taken at 1600 × 900, with the HUD hidden, a render distance of 9 chunks, a simulation distance of 6 chunks, two mipmap levels, matching FOV and no distant terrain extension.

Each comparison covers the entire original frame. There is no image registration, cropping, color correction or scene mask. RGB MAE is the mean absolute difference across all channels on a 0–255 scale. Lower is better. SSIM and MS-SSIM measure luminance structure using Rec. 709 weights. Higher is better, with 1 indicating a match in that measure. **These scores describe the sampled views. They cannot establish a percentage of feature coverage or predict every world.**

| View | Controlled RGB MAE | Controlled SSIM | Controlled MS-SSIM | Route MS-SSIM |
| --- | ---: | ---: | ---: | ---: |
| Morning river | 0.741 | 0.98751 | 0.99553 | 0.99062 |
| Birch grove | 0.823 | 0.98877 | 0.99562 | 0.99458 |
| River at noon | 1.127 | 0.97747 | 0.98784 | 0.98628 |
| Canopy | 0.832 | 0.98320 | 0.99059 | 0.99212 |
| Sand and shallow water | 1.023 | 0.98079 | 0.98808 | 0.98996 |
| Dusk | 1.181 | 0.98569 | 0.99294 | 0.99599 |
| Night | 0.127 | 0.99778 | 0.99925 | 0.99896 |
| Rain | 0.574 | 0.99127 | 0.99511 | 0.94433 |
| Solar eclipse, total | 0.024 | 0.99976 | 0.99996 | 0.99969 |
| Solar eclipse, partial | 0.122 | 0.99895 | 0.99982 | 0.99961 |
| **Mean** | **0.657** | **0.98912** | **0.99448** | **0.98922** |

**Controlled captures.** The camera position, orientation, time of day, weather and resolution matched. A test harness froze simulation ticks in disposable world copies and read the reference frame counter, elapsed animation time and precipitation tick. Horizon replayed that many frames with a constant step to reach the same elapsed time. Nine views used clear weather. The rain row averages three captures with established rain and matching precipitation clocks. The ten rows have equal weight. This procedure requires no changes to the distributed shader or the Horizon client.

**Route captures.** The same ten views were also compared without locking the simulation clocks together. The camera and elapsed shader time were matched, but moving entities, rain and temporal history could differ. Mean RGB MAE was 1.055 and SSIM was 0.98175. An additional eight-second moving rain test sampled 17 pairs with a mean timestamp gap of 88 ms. Its per-pair RGB MAE averaged 4.443. Rain direction, phase and surface ripples remain sensitive to timing.

**Other views.** The ten-view comparison uses the Overworld. The Nether, End, underwater entry, close-up entities and optional grass require separate visual checks. In an additional aerial test, identifying distant materials by their atlas coordinates reduced RGB MAE from 2.242 to 0.369. The shader still depends on the client for which faces and entities reach each pass. An underwater view entered from dry land can look different from a cold load at the same coordinates.

## Native edition

The native WGSL edition has a separate rendering path and a different set of controls. A separate eight-view test at 1600 × 900 with the two-second animation phase held fixed yielded mean RGB MAE 4.691 and MS-SSIM 0.93629. It used a clock-controlled Iris reference for that test only. Native is intended for the Horizon shader API and its performance profile. Use Fidelity for the closest visual match to the original.

## Performance sample

Horizon ran offscreen on a GeForce RTX 5070 with Vulkan, one instance at a time. The measured output was 2560 × 1440 with native resolution, render distance 24, simulation distance 12, four mipmap levels and VSync off. After loading and settling the scene, each run used a six-second Horizon benchmark. Each cell shows **mean FPS / 95th percentile GPU time in milliseconds**. These short runs exclude initial compilation and cannot predict FPS on another system or while generating new terrain.

| View | Fidelity | Balanced | Native |
| --- | ---: | ---: | ---: |
| Morning river | 77.9 / 13.63 | 110.9 / 9.72 | 137.9 / 7.53 |
| River at noon | 79.4 / 15.13 | 110.3 / 10.00 | 147.9 / 7.41 |
| Birch grove | 82.7 / 12.87 | 114.1 / 9.47 | 153.2 / 7.02 |
| Canopy | 82.5 / 12.77 | 125.2 / 8.74 | 195.3 / 5.43 |
| Night | 80.2 / 13.13 | 114.7 / 9.30 | 155.1 / 7.17 |
| Rain | 74.2 / 14.07 | 99.7 / 10.64 | 139.6 / 7.68 |

Balanced changes the volumetric lighting scale from 1.0 to 0.5 per axis. Both Fidelity profiles retain the cloud layers, full-resolution reflections, water simulation and shadow settings. Native uses the Eclipse fisheye option in this test. The optional grass resource pack was off.

## Run your own comparison

1. Use copies of the same world and the same graphics settings. Align position, yaw, pitch, FOV, time and weather. Hide the HUD. Let shadows, clouds, water and exposure settle. Capture at identical pixel dimensions.
2. Save lossless screenshots with matching names, such as `river.png`, in separate `iris` and `horizon` directories.
3. Run the following from the repository root. Only the comparison tool and its tests need the three Python packages.

```sh
python -m pip install numpy pillow "scipy>=1.10"
python tools/compare.py iris horizon --json comparison.json
python -m unittest discover -s tools -v
```

Set `ECLIPSE_SOURCE_ZIP` to the path of the pinned upstream ZIP to include the full packaging test. The test rebuilds the archive twice, checks its contents and verifies adapter wiring. Use `horizon-shader check eclipse-horizon` for Native. See [build instructions](../README.md#build-from-source).

The comparison uses an 11 × 11 Gaussian window with sigma 1.5, population covariance and valid convolution regions. The five scales use the standard MS-SSIM weights and 2 × 2 box downsampling. Inspect individual images as well. A narrow seam or a missing highlight can be noticeable despite a high whole-frame score.
