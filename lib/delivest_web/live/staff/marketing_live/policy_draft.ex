defmodule DelivestWeb.Staff.MarketingLive.PolicyDraft do
  @moduledoc false

  @defaults %{
    "name" => "",
    "scope" => "branches",
    "segment_id" => "",
    "reward_branch_id" => "",
    "bonus_amount" => "",
    "promotion_id" => "",
    "inactivity_days" => "30",
    "reward_ttl_days" => "14",
    "attribution_days" => "7",
    "experiment_mode" => "none",
    "holdout_percent" => "0",
    "initial_mode" => "future_only",
    "message_title" => "",
    "message_body" => "",
    "max_issues" => "",
    "excluded_client_ids" => "",
    "excluded_segment_ids" => ""
  }

  def empty, do: @defaults

  def from_policy(policy, exclusions) do
    @defaults
    |> Map.merge(%{
      "name" => policy.name,
      "scope" => Atom.to_string(policy.scope),
      "segment_id" => policy.segment_id,
      "reward_branch_id" => policy.reward_branch_id,
      "bonus_amount" => policy.bonus_amount && to_string(policy.bonus_amount),
      "promotion_id" => policy.promotion_id || "",
      "inactivity_days" => to_string(policy.inactivity_days),
      "reward_ttl_days" => to_string(policy.reward_ttl_days),
      "attribution_days" => to_string(policy.attribution_days),
      "experiment_mode" => Atom.to_string(policy.experiment_mode),
      "holdout_percent" => to_string(policy.holdout_percent),
      "initial_mode" => Atom.to_string(policy.initial_mode),
      "message_title" => policy.message_title,
      "message_body" => policy.message_body,
      "max_issues" => (policy.max_issues && to_string(policy.max_issues)) || "",
      "excluded_client_ids" => Enum.join(exclusions.client_ids, "\n"),
      "excluded_segment_ids" => Enum.join(exclusions.segment_ids, "\n")
    })
  end

  def split_ids(nil), do: []
  def split_ids(value), do: String.split(value, ~r/[\s,;]+/, trim: true)
end
