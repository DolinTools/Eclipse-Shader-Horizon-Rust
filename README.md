# Eclipse-Shader-Horizon-Rust

An unofficial port of [Merlin1809's Eclipse](https://github.com/Merlin1809/Eclipse-Shader) for [Horizon](https://github.com/rdbtCVS/horizon), the Rust Minecraft client. Both editions run on stock Horizon. Choose **Fidelity** for the closest match to Eclipse on Iris.

## Download version 0.6.0

For the closest match to Iris, download **[Eclipse Horizon Fidelity](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust/releases/download/v0.6.0/Eclipse-Horizon-Fidelity-0.6.0.zip)** and put the unopened ZIP in `%APPDATA%\horizon\shaderpacks` on Windows. No extra resource pack is required.

| Edition | File for version 0.6.0 | How it renders |
| --- | --- | --- |
| **Fidelity** | [Eclipse-Horizon-Fidelity-0.6.0.zip](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust/releases/download/v0.6.0/Eclipse-Horizon-Fidelity-0.6.0.zip) | Runs Eclipse's GLSL programs through Horizon's built-in shader-pack loader. Includes the original volumetric clouds, wave simulation, light propagation, reflections, temporal resolve and color pipeline. |
| **Native** | [eclipse_horizon-0.6.0.hshader](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust/releases/download/v0.6.0/eclipse_horizon-0.6.0.hshader) | Uses Horizon Shader API 0.2 and WGSL. Implements its own atmosphere, lighting, water and post-processing passes. |
| **Optional grass for Native** | [eclipse-grass-0.3.0.zip](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust/releases/download/v0.6.0/eclipse-grass-0.3.0.zip) | Adds wind-animated tufts to the grass block model. Install as a resource pack. |

The [release page](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust/releases/tag/v0.6.0) includes SHA-256 checksums. GitHub's **Source code** archives are for [building from source](#build-from-source). Use the named assets above to play. The [previous release](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust/releases/tag/v0.5.0) remains available.

## Install in Horizon

1. Open **Options → Video Settings → Shaders → Shader Packs → Open Pack Folder**.
2. Copy the **intact** shader file into that folder. The default Windows path is `%APPDATA%\horizon\shaderpacks`. On a custom installation, use `shaderpacks` inside the Horizon home that holds `options.txt`.
3. Return to **Shader Packs** and select **Eclipse-Horizon-Fidelity-0.6.0.zip** or **Eclipse Shader for Horizon (Rust)**. The first load can take a little while as Horizon compiles the programs.
4. Open the pack's settings. Fidelity starts with **Horizon Fidelity**. **Horizon Balanced** renders volumetric lighting at half resolution per axis and keeps the other profile settings.

Both editions can share the folder. Only one runs at a time. Move older `eclipse_horizon-*.hshader` files out of `shaderpacks` before installing Native, since they share a pack ID. Keep a backup if you want to roll back.

### Grass

- **Fidelity** — Enable **Procedural Grass** in the pack settings. It starts off to match the reference preset. Switching profiles resets this switch. Keep the grass resource pack disabled.
- **Native** — Open **Options → Resource Packs → Open Pack Folder**. Copy `eclipse-grass-0.3.0.zip` intact to `%APPDATA%\horizon\resourcepacks`, enable it and place it above other packs replacing the grass block model. Control the animation under **World and lighting → Waving vegetation**.

### Tuning and troubleshooting

- For a direct Java comparison, match the seed or copied terrain, coordinates, yaw, pitch, time, weather, resolution, field of view, render distance, texture filtering and mipmap levels. Allow exposure, clouds and water to settle after loading. Use the same resource packs.
- Try **Horizon Balanced** first if Fidelity is GPU-limited. Reduce shadow resolution and distance if needed. The native edition also has independent settings for **Cloud quality**, **Shadow resolution** and **Ambient occlusion**.
- For an instant solar eclipse in Native, use **Sky and weather → Solar eclipse → Total preview** or **Partial preview**, then face the Sun during daylight. Return to **Automatic** for normal play.
- If a pack is missing, check its extension and folder, then reopen the shader list. Use a Horizon build with GLSL compute and storage-image support for Fidelity or Shader API 0.2 for Native. The test client was Horizon Nightly `f1bb66f` for Minecraft 26.3.
- To roll back, select another pack, move the new files out of the pack folders, restore your previous files and select the old pack.

## What differs from Java

Fidelity uses [Eclipse 8.0.3 at `ff4b14f`](https://github.com/Merlin1809/Eclipse-Shader/tree/ff4b14fac008cf7fc1d2adf89f1e5a7047d6c4c8). Its default profile uses all four cloud layers, full-resolution reflections and volumetrics, high-quality SSAO, 3172-pixel shadows over 144 blocks, interactive water and the fisheye lens.

Horizon controls terrain meshing, distant terrain, particles, entity motion and animation clocks. The adapter uses voxel contact for interactive water and draws procedural grass in the terrain vertex and fragment programs. The stock loader does not expose Iris tessellation stages or the exact lightning position. The shader estimates a flash direction from a visible strike when enough information is available. An obscured strike can still light the sky. Integrations with Java-only mods depend on data those mods provide.

Some distant terrain faces and dropped items arrive without a material ID. Fidelity learns texture matches from identified faces and held items as you play. An unfamiliar item may lack its glow until you hold it. Ambiguous textures can keep the fallback material. Weather, immersion and exposure also depend on what happened before the current frame.

Native uses a separate temporal history, shadow projection, ambient lighting and water simulation. Its Sun can follow the Eclipse tilt while Horizon supplies the shadow map. Its automatic eclipse timing uses the lunar phase available to native packs. See [Native settings](eclipse-horizon/README.md) and [testing notes](docs/validation.md).

## Build from source

Run the commands from the repository root. No game saves, personal settings, credentials or client rebuild are needed.

### Fidelity

Install Python 3.10 or newer. Download the [pinned Eclipse source ZIP](https://github.com/Merlin1809/Eclipse-Shader/archive/ff4b14fac008cf7fc1d2adf89f1e5a7047d6c4c8.zip) and place it in the repository root. Keep it zipped.

```sh
python tools/build_fidelity.py Eclipse-Shader-ff4b14fac008cf7fc1d2adf89f1e5a7047d6c4c8.zip
```

The builder checks the selected upstream inputs against a pinned SHA-256 digest, applies the local adapters in `tools/` and `fidelity/lib/`, and creates `Eclipse-Horizon-Fidelity-0.6.0.zip`. It uses only the Python standard library. You can pass a different input path or specify `--out PATH`. A different upstream revision requires a compatibility review.

### Native

Install Git and a Rust toolchain with Cargo and Rust 1.95 or later. Use Horizon's official shader tool from the matching revision.

```sh
cargo install --locked --git https://github.com/rdbtCVS/horizon.git --rev f1bb66f353cf67f2aa4665293fc75c8d91186fc7 --bin horizon-shader horizon-shader-api
horizon-shader check eclipse-horizon
horizon-shader pack eclipse-horizon --out eclipse_horizon-0.6.0.hshader
```

If you have a local checkout of that revision, install the validator from its root with `cargo install --locked --path crates/horizon-shader-api`. See the [shader API reference](https://github.com/rdbtCVS/horizon/blob/f1bb66f353cf67f2aa4665293fc75c8d91186fc7/docs/api/shaders-reference-0.2.md).

### Optional native grass

On Windows, use the included `tar.exe`.

```powershell
tar.exe -a -cf eclipse-grass-0.3.0.zip -C eclipse-grass pack.mcmeta assets
```

On macOS or Linux, use `zip`.

```sh
(cd eclipse-grass && zip -r ../eclipse-grass-0.3.0.zip pack.mcmeta assets)
```

The resource ZIP must contain `pack.mcmeta` and `assets/` at its root.

## Credits and license

Merlin1809 created Eclipse from X0nk's Bliss, which builds on Chocapic13's Shaders. The lunar imagery comes from [NASA's Scientific Visualization Studio](https://svs.gsfc.nasa.gov/4720/). [Luc Viatour](https://lucnix.be) photographed the solar corona. The port also uses Eclipse's noise and snow textures. Benjamin Wrensch supplied the minimal AgX implementation and @64 supplied the Reinhard-Jodie implementation.

See the [upstream credits](https://github.com/Merlin1809/Eclipse-Shader/blob/ff4b14fac008cf7fc1d2adf89f1e5a7047d6c4c8/CREDITS.txt) and [license notices](LICENSE.md). The Fidelity archive preserves Eclipse's original notices and credits.
