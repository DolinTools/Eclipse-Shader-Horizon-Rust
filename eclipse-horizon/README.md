# Eclipse Shader for Horizon (Rust)

Native edition 0.6.0 uses WGSL and Horizon Shader API 0.2. Tested on Horizon Nightly `f1bb66f` for Minecraft 26.3.

## Install

1. Open **Options → Video Settings → Shaders → Shader Packs → Open Pack Folder**.
2. Copy `eclipse_horizon-0.6.0.hshader` intact into that folder. On Windows the default is `%APPDATA%\horizon\shaderpacks`. Keep one version of the native pack in that folder.
3. Select **Eclipse Shader for Horizon (Rust)** and open its settings.
4. To add grass tufts, put `eclipse-grass-0.3.0.zip` in `%APPDATA%\horizon\resourcepacks` and enable it in **Options → Resource Packs**.

## Settings

- **Sky and weather** controls layered clouds, solar eclipses, aurora, snow and rainbows. Use **Solar eclipse → Total preview** or **Partial preview** during daylight. Automatic mode follows Horizon's lunar phases. The default Sun tilt follows Eclipse. Turn off **Eclipse sun path** to align with the client shadow direction.
- **World and lighting** controls soft shadows, colored glass, indirect lighting, contact shadows and animated vegetation. **Water and glass** controls the reflection pass, refraction, interactive waves and caustics.
- **Camera and lens** controls temporal and spatial antialiasing, sharpening, lens droplets, fisheye, depth of field and motion blur. Turn off **Fisheye lens** for a straight perspective.
- **Exposure and color** controls exposure adaptation, white balance, bloom, tone mapping and saturation.

The native edition uses its own sky lookup, temporal history, screen-space light transport and reflections. Shadows use Horizon's projection. Distant reflections, lightning, grass geometry and automatic eclipse dates can differ from Eclipse on Iris. For the original GLSL rendering pipeline on the same Horizon client, select the separate **Fidelity** ZIP and disable the optional grass resource pack.

## Credits

Eclipse by Merlin1809 builds on Bliss by X0nk and Chocapic13's Shaders. The moon textures come from NASA's Scientific Visualization Studio, the solar corona photo from Luc Viatour, and the noise and snow maps from Eclipse. See [upstream credits](https://github.com/Merlin1809/Eclipse-Shader/blob/ff4b14fac008cf7fc1d2adf89f1e5a7047d6c4c8/CREDITS.txt), the included [license notices](LICENSE.md) and the [project repository](https://github.com/DolinTools/Eclipse-Shader-Horizon-Rust) for source and build instructions.
