# Stage 1 form baselines

These are source snapshots for the later compact settings and long form pilots. The two examples in `/staff/foundation-gallery?view=settings` use only LiveView fixture assigns. Their save events update an in-memory snapshot; neither event calls `Repo`, `Identity`, `Crm`, or a provider.

## Branch preorders and kitchen

Source: `lib/delivest_web/live/staff/branch_live/branch_form_component.ex` (`branch-form`, `form_params/3`, `section_params/2`) and the `FulfillmentSettings` and `KitchenSettings` embeds.

| Section | Submitted names | Values and rules |
| --- | --- | --- |
| Preorders | `branch_form[fulfillment][preorder_enabled]`; when enabled, `preorder_when_closed` and `preorder_days` under the same prefix | Checkboxes submit `"true"` or `"false"`; days is an integer from 0 to 30. When disabled, the dependent fields are omitted from persistence and retained as `preorder_draft[preorder_days]` and `preorder_draft[preorder_when_closed]` for reconnect recovery. |
| Kitchen | `branch_form[kitchen][enabled]`, `branch_form[kitchen][lead_minutes]` | Checkbox submits `"true"` or `"false"`; minutes is an integer from 0 to 1440. Kitchen and preorders are separate real settings sections with separate saves. |

Real events are `validate`, `save`, `discard`, and `reload`, targeted at the branch LiveComponent. `validate` builds a `BranchForm` changeset; `save` checks the changeset and calls `Identity.update_branch` with an expected baseline. On error the form retains the draft; on conflict the staff member reviews or reloads. The gallery's combined compact example shows the two field groups together for comparison. Its `baseline_compact_validate` and `baseline_compact_save` events never perform real persistence.

## Frontpad

Source: `lib/delivest_web/live/staff/integration_live/frontpad/setup.ex` (`frontpad-settings`), `frontpad.ex` (`settings_params/2`, `validate`, `save`) and `Delivest.Integrations.Frontpad.Settings`.

| Group | Submitted names under `crm[frontpad]` | Current behavior |
| --- | --- | --- |
| Connection | `api_key`, `affiliate` | Password input renders empty even when a key is saved; saved key is indicated by a mask in the placeholder. An empty `api_key` is removed by the settings changeset so the existing key is kept. |
| Order sending | `price_override`, `delivery_article`, `sync_stops` | Checkboxes submit `"true"` or `"false"`; nonempty delivery article must contain digits. |
| Statuses | `status_reconciliation`, `statuses[accepted]`, `statuses[preparing]`, `statuses[ready]`, `statuses[delivering]`, `statuses[completed]`, `statuses[cancelled]` | Status codes are strings. The provider reports at most five status codes per order. |
| Payments | `payments[cash]`, `payments[card_offline]`, `payments[online]` | Optional digit strings; fallback is cash 1 and card 2, with online falling back to card. |
| Marks | `tags[app]`, other order source keys, `tags[paid_online]` | Optional digit strings. The concrete source keys come from `OrderSource.all/0`. |

The form has one `validate` and one `save` event. Both drop submitted top-level `provider` and `enabled`; the real save calls `Crm.update_branch_settings` for the active branch after its permission check. `can_edit` disables the fieldset. The provider switch warning is independent of the form groups. The gallery's `baseline_frontpad_validate` and `baseline_frontpad_save` events use a small representative subset of the real keys, with separate fixture state. The API key is never copied into a status attribute or test assertion.

## Gallery verification

`test/delivest_web/live/staff/foundation_gallery_live_test.exs` checks nested names, disabled preorder handling, draft retention after validation, Frontpad nested codes, and independent save snapshots. The examples intentionally use existing `form_section` and `input` components; layout migration belongs to later stages.
