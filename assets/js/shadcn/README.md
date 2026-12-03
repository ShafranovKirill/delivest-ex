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

## Staff branch picker

The branch picker reuses this bundle and the New York v4 source. The Phoenix
header keeps the authorized links in HEEx. A LiveView hook lazy-loads React on
the first expansion and passes the IDs and labels of those links to Combobox.
Selection activates the corresponding link. The existing staff branch
controller checks access and decides where to redirect. Closing the picker
unmounts the React root and its portal. The rendered links also work when the
optional module cannot load.

The assets project carries the New York configuration in `components.json`.
To inspect the source recipe, run this from `assets/`:

```sh
npm --prefix shadcn-cli ci
./shadcn-cli/node_modules/.bin/shadcn view https://ui.shadcn.com/r/styles/new-york-v4/combobox.json
```

The versions of Base UI, Radix, React and the class utilities are pinned in
`package-lock.json`. The pinned inspection CLI uses its own lockfile in `assets/shadcn-cli`, independent of the Phoenix build.

## Staff Calendar and Toast

The Calendar and Toast sources in `ui/` are from the shadcn/ui Base Vega
registry, adapted to the local Button, Lucide icons and admin tokens.

- https://ui.shadcn.com/r/styles/base-vega/calendar.json
- https://ui.shadcn.com/r/styles/base-vega/toast.json

The `shadcn_staff` build shares React and common dependencies between the branch picker and staff controls. Calendar and Toast load on demand.
Calendar writes to the original Phoenix form inputs. A range updates both
dates before dispatching the change event. Toast reads the staff layout's
Phoenix flashes and clears them through the existing LiveView event.

## Staff Select

The Select source comes from the [Base Vega Select registry](https://ui.shadcn.com/r/styles/base-vega/select.json).
The wrapper resolves local imports, uses Lucide icons, and accepts a portal container so the popup stays inside its owning form panel or modal.
Single-value controls keep their native select for server HTML and form submission. The staff hook loads the interactive picker when a control enters the viewport and updates it when LiveView patches the options. Multiple choice and the searchable segment picker keep their respective interactions.

## Staff command palette

The Command source in `ui/command.tsx` comes from the official [Base Vega registry](https://ui.shadcn.com/r/styles/base-vega/command.json) (SHA-256 `efba59a65d4d89afa86d314fada751a1876addf3bd6d76a1db96692b52a4606e`). Local changes resolve InputGroup and class utilities, use Lucide icons, and allow CommandItem to render a navigation anchor. The existing native dialog supplies the modal shell. The lazy React entry uses cmdk keyboard selection with the local filter disabled. Phoenix supplies the authorized results and URLs and handles navigation. The server-rendered search form and links also work if the optional module fails to load.

## Staff confirmations

The [Base Vega AlertDialog registry](https://ui.shadcn.com/r/styles/base-vega/alert-dialog.json) supplies the confirmation content, actions and keyboard interaction. The local adapter selects a stable portal container and optionally forwards a backdrop click for existing cancel-on-backdrop flows. The ignored React root calls the original server-bound buttons, including their component targets. A native dialog handles the first paint, module load failures and confirmations over an already open native dialog. Sheets and dialogs containing live forms, streams or uploads use the browser top layer to preserve the identity of LiveView-owned children.

Staff controls with Phoenix `data-confirm` use the same confirmation shell. Hovering or focusing an action starts loading the widget. Each click selects the available renderer once, so the active confirmation keeps its buttons and keyboard focus while the module loads. Accepting replays one click on the original control with its LiveComponent target, method, values and modifier keys. Cancelling leaves the action untouched. A changed target, changed action or navigation invalidates the pending request.

## Staff dropdown menus

The [Base Vega DropdownMenu registry](https://ui.shadcn.com/r/styles/base-vega/dropdown-menu.json) supplies the menu, popup and items. A LiveView link or button remains authoritative for each action. The adapter anchors the popup to the existing trigger, including inside fullscreen workspaces and native modal dialogs. Menus with nested form controls retain the original interactive subtree.
