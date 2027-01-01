# Relationship directory

```mermaid
flowchart LR
  node_marketing_policy["marketing_policy"] -->|"links.marketing_policy_branches"| node_branch["branch"]
  node_marketing_policy["marketing_policy"] -->|"links.marketing_policy_excluded_clients"| node_client["client"]
  node_marketing_policy["marketing_policy"] -->|"links.marketing_policy_excluded_segments"| node_segment["segment"]
  node_product["product"] -->|"links.popular_products"| node_branch["branch"]
  node_segment["segment"] -->|"links.segment_branches"| node_branch["branch"]
  node_segment["segment"] -->|"links.segment_manual_members"| node_client["client"]
  node_branch["branch"] -->|"ownership.branch_categories"| node_category["category"]
  node_branch["branch"] -->|"ownership.branch_products"| node_product["product"]
  node_branch["branch"] -->|"ownership.branch_stocks"| node_stock["stock"]
  node_category["category"] -->|"ownership.category_owners"| node_branch["branch"]
  node_product["product"] -->|"ownership.product_owners"| node_branch["branch"]
  node_stock["stock"] -->|"ownership.stock_owners"| node_branch["branch"]
```

## `links.marketing_policy_branches` (v1)

`marketing_policy` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/links.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `service` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects marketing. [Denial test](../test/delivest/relations_links_test.exs)
- `detach` for `service` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects marketing. [Denial test](../test/delivest/relations_links_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)

## `links.marketing_policy_excluded_clients` (v1)

`marketing_policy` → `client` · `many_to_many` · [Definition](../lib/delivest/relations/links.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `service` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects marketing. [Denial test](../test/delivest/relations_links_test.exs)
- `detach` for `service` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects marketing. [Denial test](../test/delivest/relations_links_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)

## `links.marketing_policy_excluded_segments` (v1)

`marketing_policy` → `segment` · `many_to_many` · [Definition](../lib/delivest/relations/links.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `service` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects marketing. [Denial test](../test/delivest/relations_links_test.exs)
- `detach` for `service` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects marketing. [Denial test](../test/delivest/relations_links_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)

## `links.popular_products` (v1)

`product` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/links.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `service` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects menu. [Denial test](../test/delivest/relations_links_test.exs)
- `detach` for `service` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects menu. [Denial test](../test/delivest/relations_links_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)

## `links.segment_branches` (v1)

`segment` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/links.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `service` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects segments. [Denial test](../test/delivest/relations_links_test.exs)
- `detach` for `service` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects segments. [Denial test](../test/delivest/relations_links_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)

## `links.segment_manual_members` (v1)

`segment` → `client` · `many_to_many` · [Definition](../lib/delivest/relations/links.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `service` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects segments. [Denial test](../test/delivest/relations_links_test.exs)
- `detach` for `service` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects segments. [Denial test](../test/delivest/relations_links_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_links_test.exs)

## `ownership.branch_categories` (v2)

`branch` → `category` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `editor` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `detach` for `editor` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `search_set` for `service` via `search/2`, profile `internal`, archive policy `retained`, at most 1 source calls, modes any, all, up to 256 candidates, 65536/65536 input/output bytes, 5000 ms. [Denial test](../test/delivest/relations_020_contract_test.exs)
- `union` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.branch_products` (v2)

`branch` → `product` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `editor` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects dependent_stories, menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `detach` for `editor` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects dependent_stories, menu. [Denial test](../test/delivest/relations_directory_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `search_set` for `service` via `search/2`, profile `internal`, archive policy `retained`, at most 1 source calls, modes any, all, up to 256 candidates, 65536/65536 input/output bytes, 5000 ms. [Denial test](../test/delivest/relations_020_contract_test.exs)
- `union` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.branch_stocks` (v1)

`branch` → `stock` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `attach` for `editor` via `command/2`, profile `internal`, archive policy `active`, requires `edit_all`, affects stories. [Denial test](../test/delivest/relations_directory_test.exs)
- `detach` for `editor` via `command/2`, profile `internal`, archive policy `maintenance`, requires `edit_all`, affects stories. [Denial test](../test/delivest/relations_directory_test.exs)
- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `union` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)

## `ownership.category_owners` (v2)

`category` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `preloaded.sequence` for `service` via `authorize_projection/2`, profile `snapshot`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_020_contract_test.exs)

## `ownership.product_owners` (v2)

`product` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `preloaded.sequence` for `service` via `authorize_projection/2`, profile `snapshot`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_020_contract_test.exs)

## `ownership.stock_owners` (v1)

`stock` → `branch` · `many_to_many` · [Definition](../lib/delivest/relations/ownership.ex)

Scope `installation` · Policy `service` · Lifecycle `retained` · Sources `direct`

- `exists` for `service` via `read/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
- `grouped` for `service` via `load_set/2`, profile `internal`, archive policy `retained`, at most 1 source calls. [Denial test](../test/delivest/relations_directory_test.exs)
