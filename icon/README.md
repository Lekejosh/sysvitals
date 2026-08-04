# SysVitals — icon set

Two marks, one identity.

**Full lockup** (app icon): a rounded instrument module with a vitals trace running through it. The systolic spike **pierces the top edge** — the frame breaks to let the signal out. That break is the signature: it's the threshold-alert feature drawn as geometry, and it's what stops this reading as a stock EKG-in-a-box. The trace ends in a filled dot: the current live reading, the same thing the panel's sparklines show.

**Reduced mark** (menu bar): the frame drops away, the signal remains — trace plus live dot, drawn wide rather than square.

## Why two

The framed lockup collapses below about 20px — the near-vertical spike and the baseline merge with the frame and it reads as a grid symbol. `smallsize-study.png` shows the test. So the frame is a large-size affordance only:

| Rendered size | Art used |
|---|---|
| ≥ 128px | full lockup |
| ≤ 64px | reduced mark |

This split is already baked into `AppIcon.icns` and `AppIcon.iconset` — the 16/32/64px slots carry the reduced mark, so the icon stays legible in Finder list view and small Dock sizes.

## Contents

```
AppIcon.icns              ready to ship (10 slots, 16→1024, validated)
AppIcon.iconset/          the same PNGs, for Assets.xcassets or iconutil
AppIcon-1024.png          master render
AppIcon.svg               editable vector source, self-contained
MenuBar/
  SysVitalsTemplate.svg   22×16pt template source
  SysVitalsTemplate.png   22×16 @1x
  SysVitalsTemplate@2x.png 44×32 @2x
Source/
  Mark-Lockup.svg         flat mark, uses currentColor — for README/docs
  mark_geometry.py        parametric geometry, if you want to re-derive sizes
preview.png               all surfaces, accent-tint proofs
smallsize-study.png       the legibility test behind the two-mark split
```

## Specs

- Body: true superellipse (n=5) on the Big Sur 1024/824 grid — continuous curvature, no arc-to-line seam. 152px padding around the glyph.
- Fill: `#1F1F22` → `#0A0A0B` vertical, with a 7.5% crown light and a 20% white hairline along the inside top edge.
- Frame stroke `#6F757E`; trace white, fading to `#6E747E` at its tail so the line reads as moving left→right.
- No colour accent. The only warmth is the soft glow under the trace.

## Wiring it up

**App icon.** Drop `AppIcon.icns` in and point `CFBundleIconFile` at it, or drag the `.iconset` PNGs into your `AppIcon` set in `Assets.xcassets`. To regenerate after edits: `iconutil -c icns AppIcon.iconset`.

**Menu bar.** Add the two PNGs to an image set named `SysVitalsTemplate` and set **Render As → Template Image** in the attributes inspector.

```swift
let item = NSStatusBar.system.statusItem(withLength: .variableLength)
if let button = item.button {
    let image = NSImage(named: "SysVitalsTemplate")
    image?.size = NSSize(width: 22, height: 16)   // point size, not pixels
    image?.isTemplate = true                      // macOS handles tinting
    button.image = image
}
```

Set `isTemplate` explicitly even though the name ends in `Template` — the filename convention only applies to images loaded from a bundle path, not from an asset catalog.

And for the no-Dock-icon behaviour, in `Info.plist`:

```xml
<key>LSUIElement</key><true/>
```

## Notes

- The 1x template PNG is included for completeness, but every Mac since 2016 is Retina and will use `@2x`. If you need to support a non-Retina display, the 1x art is worth hand-nudging onto the pixel grid.
- `Mark-Lockup.svg` uses `currentColor`, so it inherits text colour in a GitHub README and works in both light and dark mode.
- Everything here is generated from `Source/mark_geometry.py`; the clearances (spike overshoot, gap balance, dot spacing) are all derived rather than eyeballed, so changing one stroke weight recomputes the rest.
