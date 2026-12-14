# Server-rendered Lucide icons

`icons.json` contains exact SVG child geometry from **lucide-react 1.87.0**,
already pinned in `assets/package.json` and `assets/package-lock.json`.
Source: <https://github.com/lucide-icons/lucide>.

Regenerate from `server/assets` after `npm ci`:

```sh
node scripts/generate_lucide_icons.mjs
```

The generator checks the exact package version, extracts only the named subset,
omits React reconciliation keys, and copies the upstream ISC/Feather MIT license.
The resulting data is checked in and compiled into Phoenix. Rendering needs no
Node installation, JavaScript, network requests or client-side hydration.

Use `<.icon name="panel-left" />` (or `lucide-panel-left`) in HEEx. Existing
`hero-*` inputs resolve through explicit semantic aliases to Lucide geometry;
`-solid` and `-mini` inputs use the same consistent Lucide stroke style.
Unknown names fail explicitly instead of displaying a placeholder.

To add an icon, extend the generator's `extra` list or alias map and regenerate.
All UI geometry uses Lucide's 24×24 view box, round joins/caps and 2px stroke.
