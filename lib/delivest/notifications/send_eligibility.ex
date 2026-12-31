defmodule Delivest.Notifications.SendEligibility do
  @moduledoc "Checks a claimed delivery immediately before its transport attempt."

  alias Delivest.{Features, Notifications}

  def check(args, notice, channel) when channel in [:browser, :native] do
    cond do
      not current_generation?(args, notice) ->
        {"canceled", "feature_disabled"}

      not Notifications.current_source?(notice, :send) ->
        {"canceled", "source_inactive"}

      channel == :browser and not Notifications.consent?(notice.client_id, :push) ->
        {"skipped", "no_consent"}

      true ->
        :ok
    end
  end

  def current_generation?(args, notice) do
    args["optional_feature"] == "notifications" and
      args["source_feature"] == notice.source_feature and
      args["scope_key"] == "branch:" <> notice.branch_id and
      args["generation_franchise"] == notice.notification_generation_franchise and
      args["generation_branch"] == notice.notification_generation_branch and
      Enum.all?(Notifications.send_locks(notice), fn {feature, scope, token} ->
        Features.still_enabled?(feature, scope, token)
      end)
  end
end
