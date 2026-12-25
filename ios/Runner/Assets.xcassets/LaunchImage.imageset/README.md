# Veil native launch mark

The transparent white line mark is supplied at 96pt in 1x, 2x and 3x scales.
`Base.lproj/LaunchScreen.storyboard` centers it on an opaque black canvas.
The main storyboard is also black to avoid a white frame before Flutter draws.

Regenerate these PNGs and the launcher icons from the repository root on Windows:

```powershell
./tool/generate_brand_assets.ps1
```

The deterministic renderer uses the same path coordinates and stroke proportion
as `_VeilMarkPainter` in `lib/widgets/common_widgets.dart`. App icons are opaque;
only these launch-mark images include transparency.
