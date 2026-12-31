# Relationship directory

```mermaid
flowchart LR
  node_branch["branch"] -->|"ownership.branch_categories"| node_category["category"]
  node_branch["branch"] -->|"ownership.branch_products"| node_product["product"]
  node_branch["branch"] -->|"ownership.branch_stocks"| node_stock["stock"]
  node_category["category"] -->|"ownership.category_owners"| node_branch["branch"]
  node_product["product"] -->|"ownership.product_owners"| node_branch["branch"]
  node_stock["stock"] -->|"ownership.stock_owners"| node_branch["branch"]
```

## `ownership.branch_categories` (v1)

`branch` → `category` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `editor` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `detach` for `editor` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `union` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.branch_products` (v1)

`branch` → `product` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `editor` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects dependent_stories, menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `detach` for `editor` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects dependent_stories, menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `union` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.branch_stocks` (v1)

`branch` → `stock` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `editor` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects stories. [Denial test](../test/delivest/relations_directory_test.exs)
- `detach` for `editor` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects stories. [Denial test](../test/delivest/relations_directory_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `union` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.category_owners` (v1)

`category` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.product_owners` (v1)

`product` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.stock_owners` (v1)

`stock` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

