# Eclipse Shader for Horizon (Rust)

Version 0.5.0 uses Horizon Shader API 0.2. Tested on Horizon Nightly `f1bb66f` for Minecraft 26.3.

## Install

1. In Horizon, go to **Options → Video Settings → Shaders → Shader Packs → Open Pack Folder**.
2. Copy `eclipse_horizon-0.5.0.hshader` into `shaderpacks`. The usual Windows path is `%APPDATA%\horizon\shaderpacks`. Keep the archive intact.
3. Select **Eclipse Shader for Horizon (Rust)** in the shader-pack list.

To add optional 3D grass, copy `eclipse-grass-0.3.0.zip` into Horizon's `resourcepacks` folder and enable **Eclipse Grass for Horizon** in **Options → Resource Packs**.

## Using the pack

- **Sky and weather** controls clouds, solar eclipses, aurora, and rainbows. Use **Solar eclipse → Total preview** or **Partial preview** to preview an eclipse during the day.
- **World and lighting** controls shadows, occlusion, and vegetation. Its **Water and glass** page includes waves, reflections, caustics, and refraction.
- **Camera and lens** controls the optional fisheye lens, depth of field, and motion blur. **Exposure and color** includes auto exposure, tone mapping, and color controls.

The Overworld uses layered lit clouds, colored shadows, refractive water, and persistent waves. The Nether has volumetric plumes and haze, and the End has a volumetric vortex, void fog, and distant flashes. The port uses the stock Horizon sun path and an independent spatial antialiasing pass. The Iris original uses its own projections and temporal passes.

For building, credits, more details, and release downloads, see the [project repository](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust). See the included [LICENSE.md](LICENSE.md) for upstream and third-party notices.
