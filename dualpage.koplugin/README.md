# Dual page

A KOReader plugin that shows two PDF/CBZ/DjVu pages side by side when the device is in landscape.
It is a stripped-down rewrite of comicreader.koplugin that keeps only the dual page view.

## What works in dual mode

- **Page Crop** (auto / semi-auto / manual) is applied to both pages when **Zoom to: content** is selected,
  so blank margins are cut and the spread fills more of the screen. Both pages share the same vertical
  crop so their lines stay aligned.
- **Fit: full / width / height** applies to the whole spread. If the spread is bigger than the screen,
  page turns pan through it (along the line, then down) before moving to the next pair.
- **Zoom to: columns / rows / manual** use the zoom factor on top of a width fit.
- Taps, links and highlights map to the right page.
- The next spread is pre-rendered (with its own zoom) for fast page turns.

## Settings

- Bottom menu → page view tab → **Page Mode: single / dual / dual cover** (per book). 'dual cover' shows the
  first page alone and centered, then pairs pages 2-3, 4-5...
- Main menu → typeset tab → **Dual page mode**: on/off for this book, first page is cover,
  right to left (manga), and the default for new books (on).
- Dispatcher/gesture actions: toggle dual page mode, toggle cover, toggle right to left.

Dual pages are only shown in landscape, in page view (not continuous) and without reflow.

## Installation

Copy `dualpage.koplugin` into KOReader's `plugins` folder and remove any old `comicreader.koplugin`.
