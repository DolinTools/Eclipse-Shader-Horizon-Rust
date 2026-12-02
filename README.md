# Eclipse-Shader-Horizon-Rust

An unofficial native WGSL port of [Merlin1809's Eclipse Shader](https://github.com/Merlin1809/Eclipse-Shader) for [Horizon](https://github.com/rdbtCVS/horizon), the Rust Minecraft client. The port uses Horizon Shader API **0.2** and was tested with Horizon Nightly `f1bb66f` for Minecraft 26.3. It runs on the stock client.

## Download

Open the [v0.5.0 release](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust/releases/tag/v0.5.0) and download `eclipse_horizon-0.5.0.hshader`. Download `eclipse-grass-0.3.0.zip` if you also want the optional 3D grass tufts.

## Install the shader

1. In Horizon, open **Options → Video Settings → Shaders → Shader Packs**.
2. Click **Open Pack Folder** and copy `eclipse_horizon-0.5.0.hshader` into that folder. On Windows, the default is `%APPDATA%\horizon\shaderpacks`. Keep the file as a `.hshader` archive.
3. Select **Eclipse Shader for Horizon (Rust)** in the list. If you are upgrading, keep one version of Eclipse in `shaderpacks` so Horizon can resolve its pack ID unambiguously.

If you use a custom Horizon home, put the file in its `shaderpacks` subfolder beside `options.txt`. For Iris, use the [upstream Eclipse package](https://github.com/Merlin1809/Eclipse-Shader). [Horizon shader-pack guide](https://github.com/rdbtCVS/horizon/blob/f1bb66f353cf67f2aa4665293fc75c8d91186fc7/docs/shaders.md#trying-a-pack-in-the-game)

## Install the optional grass pack

1. Open **Options → Resource Packs → Open Pack Folder** in Horizon.
2. Copy `eclipse-grass-0.3.0.zip` into the `resourcepacks` folder. On Windows, the default is `%APPDATA%\horizon\resourcepacks`. Keep the ZIP intact.
3. Enable `eclipse-grass-0.3.0.zip` in the resource-pack list. Place it above packs that replace the grass block model if you want Eclipse's tufts to take precedence.

The grass pack adds block-model tufts on exposed grass. **World and lighting → Waving vegetation** controls their animation.

## Features

- Layered volumetric clouds with self-shadowing, volumetric light shafts, aurora, rainbows, and configurable solar eclipses.
- Refractive water and glass, reflections, rain ripples, foam, caustics, underwater lighting, and interactive waves that spread after swimming.
- Soft and colored glass shadows, contact shadows, screen-space indirect lighting, and LabPBR materials.
- Volumetric plumes and haze in the Nether, plus a vortex, void fog, and flashes in the End.
- Auto exposure, AgX and other tone-mapping curves, bloom, optional fisheye lens, depth of field, spatial antialiasing, and adaptive sharpening.

For an eclipse preview, set **Sky and weather → Solar eclipse → Total preview** or **Partial preview**, then look toward the Sun during the day. **Balanced** is the default cloud quality.

## Build from source

The shader source is in `eclipse-horizon/`. Horizon runs the WGSL files directly through its shader API. To validate and package them, install `horizon-shader` from the matching Horizon source revision. A Rust toolchain with Cargo (Rust **1.95** or later) and Git are required.

```sh
cargo install --locked --git https://github.com/rdbtCVS/horizon.git --rev f1bb66f353cf67f2aa4665293fc75c8d91186fc7 --bin horizon-shader horizon-shader-api
horizon-shader check eclipse-horizon
horizon-shader pack eclipse-horizon --out eclipse_horizon-0.5.0.hshader
```

Run the last two commands from this repository's root. If you already have the matching Horizon checkout, you can install the tool from it with `cargo install --locked --path crates/horizon-shader-api`. [Shader API 0.2 reference](https://github.com/rdbtCVS/horizon/blob/f1bb66f353cf67f2aa4665293fc75c8d91186fc7/docs/api/shaders-reference-0.2.md)

Build the grass pack from the same repository root. On Windows, use the included `tar.exe`.

```powershell
tar.exe -a -cf eclipse-grass-0.3.0.zip -C eclipse-grass pack.mcmeta assets
```

On macOS or Linux, use `zip`.

```sh
(cd eclipse-grass && zip -r ../eclipse-grass-0.3.0.zip pack.mcmeta assets)
```

The ZIP contains `pack.mcmeta` and `assets/` at its root.

## Differences from the Iris shader

Horizon uses its own sun path, shadow projection, terrain LOD, and materials. This port uses spatial antialiasing and approximates sky reflections outside the visible frame. Grass tufts use block models, and the End island's shadows use screen-space contact tests. Terrain tessellation, positional Overworld lightning shadows, voxel light propagation, Iris temporal antialiasing, and Iris-specific integrations are outside this release.

## Credits and license

- **Merlin1809** created Eclipse. **X0nk** developed Bliss from the original **Chocapic13** shaders.
- The lunar maps originate from [NASA's Scientific Visualization Studio](https://svs.gsfc.nasa.gov/4720/). The solar corona photograph is by [Luc Viatour](https://lucnix.be). The lunar maps, the corona, and the cloud-noise texture were adapted from or provided by the upstream pack. [Upstream credits](https://github.com/Merlin1809/Eclipse-Shader/blob/e89e6c6eda248ae946480bd131db1b2a0a0f5c9e/CREDITS.txt)
- Benjamin Wrensch supplied the minimal AgX implementation. The additional tone-mapping curves are credited to their respective authors in the shader source and upstream project.

See [LICENSE.md](LICENSE.md) for upstream notices and third-party license terms.
