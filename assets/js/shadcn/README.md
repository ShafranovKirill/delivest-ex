# Gallery Combobox source

The five files in `ui/` were copied on 2026-12-03 from the official shadcn/ui
`new-york-v4` registry items:

- https://ui.shadcn.com/r/styles/new-york-v4/combobox.json
- https://ui.shadcn.com/r/styles/new-york-v4/button.json
- https://ui.shadcn.com/r/styles/new-york-v4/input-group.json
- https://ui.shadcn.com/r/styles/new-york-v4/input.json
- https://ui.shadcn.com/r/styles/new-york-v4/textarea.json

These are the registry items used by `shadcn add combobox` and its component
dependencies. The only source changes are local import paths: `cn` resolves to
`../cn.js` and `@/registry/new-york-v4/ui/*` resolves to sibling `ui/*` files.
`cn.js` implements the registry's class merge helper using `clsx` and
`tailwind-merge`. The Combobox registry response had SHA-256
`ecc152a123416631dd63058fdd92834a690947dd71b8b9746c6889b0aadb934b`.
