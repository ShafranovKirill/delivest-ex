defmodule Delivest.Intake do
  alias Delivest.{Audit, Identity, LocalTime}
  alias Delivest.Identity.Branch
  alias Delivest.Identity.Branch.{BranchInfo, IntakeSettings}
  alias Delivest.Oms.Orders.Notifier

  @pause_minutes [15, 30, 60]
  @load_minutes [10, 20, 30, 45, 60]

  def subscribe(branch_id), do: Phoenix.PubSub.subscribe(Delivest.PubSub, topic(branch_id))
  def unsubscribe(branch_id), do: Phoenix.PubSub.unsubscribe(Delivest.PubSub, topic(branch_id))

  def pause_minutes, do: @pause_minutes
  def load_minutes, do: @load_minutes

  def status(branch_id, now \\ DateTime.utc_now()) do
    case Identity.get_branch(branch_id, preload: :info) do
      {:ok, %{info: %BranchInfo{intake: %IntakeSettings{} = intake}}} -> status_of(intake, now)
      _ -> %{mode: :normal, extra_minutes: 0, until: nil, reason: nil}
    end
  end

  def accepting?(branch_id), do: status(branch_id).mode != :paused

  def extra_minutes(branch_id), do: status(branch_id).extra_minutes

  def status_of(%IntakeSettings{} = intake, now) do
    cond do
      active?(intake.paused_until, now) ->
        %{
          mode: :paused,
          extra_minutes: 0,
          until: intake.paused_until,
          reason: intake.pause_reason
        }

      active?(intake.load_until, now) and (intake.load_minutes || 0) > 0 ->
        %{mode: :load, extra_minutes: intake.load_minutes, until: intake.load_until, reason: nil}

      true ->
        %{mode: :normal, extra_minutes: 0, until: nil, reason: nil}
    end
  end

  def pause(staff, %Branch{} = branch, duration, reason \\ nil) do
    update(
      staff,
      branch,
      "intake.paused",
      fn info ->
        %{
          paused_until: pause_until(duration, info),
          pause_reason: blank_to_nil(reason)
        }
      end
    )
  end

  def start_load(staff, %Branch{} = branch, minutes, duration) when is_integer(minutes) do
    update(
      staff,
      branch,
      "intake.load_started",
      fn info ->
        %{
          load_minutes: minutes,
          load_until: pause_until(duration, info)
        }
      end
    )
  end

  def resume(staff, %Branch{} = branch) do
    update(staff, branch, "intake.resumed", fn _info ->
      %{
        paused_until: nil,
        pause_reason: nil,
        load_minutes: 0,
        load_until: nil
      }
    end)
  end

  @doc "Top-level bulk update; do not nest in another transaction because notification follows this commit."
  def pause_many(staff, %Branch{} = branch, selected_ids, duration, reason) do
    update_many(staff, branch, selected_ids, "intake.paused", fn info ->
      %{paused_until: pause_until(duration, info), pause_reason: blank_to_nil(reason)}
    end)
  end

  @doc "Top-level bulk update; do not nest in another transaction because notification follows this commit."
  def start_load_many(staff, %Branch{} = branch, selected_ids, minutes, duration) do
    update_many(staff, branch, selected_ids, "intake.load_started", fn info ->
      %{load_minutes: minutes, load_until: pause_until(duration, info)}
    end)
  end

  defp update_many(staff, branch, selected_ids, action, attrs_for_branch)
       when is_list(selected_ids) do
    case Identity.update_intake_many(staff, branch, selected_ids, action, attrs_for_branch) do
      {:ok, updated} ->
        Enum.each(updated, fn {target, event} ->
          notify_changed(target.id)
          Audit.publish(event)
        end)

        {:ok, :ok}

      error ->
        error
    end
  end

  defp update_many(_staff, _branch, _selected_ids, _action, _attrs_for_branch),
    do: {:error, :forbidden}

  defp update(staff, branch, action, attrs_for_info) do
    with {:ok, {%{info: %BranchInfo{} = info}, attrs}} <-
           Identity.update_intake(staff, branch, attrs_for_info) do
      notify_changed(branch.id)

      Audit.record(staff, action, branch,
        metadata: Map.new(attrs, fn {k, v} -> {k, to_string(v)} end)
      )

      {:ok, status_of(info.intake, DateTime.utc_now())}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp notify_changed(branch_id) do
    Cachex.del(:branch_cache, branch_id)
    Notifier.branch_changed(branch_id)
    Phoenix.PubSub.broadcast(Delivest.PubSub, topic(branch_id), {:intake_changed, branch_id})
  end

  defp topic(branch_id), do: "intake:#{branch_id}"

  defp pause_until(:end_of_day, %BranchInfo{} = info) do
    zone = LocalTime.timezone(info)
    today = DateTime.utc_now() |> DateTime.shift_zone!(zone) |> DateTime.to_date()
    today |> LocalTime.end_of_day_utc(zone) |> DateTime.truncate(:second)
  end

  defp pause_until(minutes, _info) when is_integer(minutes),
    do: DateTime.utc_now() |> DateTime.add(minutes, :minute) |> DateTime.truncate(:second)

  defp active?(%DateTime{} = until, now), do: DateTime.compare(until, now) == :gt
  defp active?(_until, _now), do: false

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: String.trim(value)
end
