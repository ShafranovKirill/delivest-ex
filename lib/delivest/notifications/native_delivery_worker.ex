defmodule Delivest.Notifications.NativeDeliveryWorker do
  @moduledoc "One durable RuStore attempt per active device. Provider acceptance is not handset delivery."
  use Oban.Worker, queue: :notifications, max_attempts: 1
  import Ecto.Query

  alias Delivest.{Features, Notifications, Repo}
  alias Delivest.Mobile.{Devices, Rustore}
  alias Delivest.Notifications.{Dispatch, Intent, MarketingPushLimiter, NativeDelivery}

  @impl Oban.Worker
  def timeout(_job), do: 30_000

  @impl Oban.Worker
  def perform(%Oban.Job{id: job_id, args: %{"delivery_id" => id} = args}) do
    claimed =
      case Repo.get(NativeDelivery, id) |> Repo.preload(intent: :notification) do
        %NativeDelivery{intent: %Intent{notification: notice}} ->
          if current_generation?(args, notice) do
            Features.with_enabled_many(Notifications.send_locks(notice), fn ->
              claim(id, job_id)
            end)
          else
            {:error, :disabled}
          end

        _ ->
          {:ok, nil}
      end

    case claimed do
      {:ok, %NativeDelivery{} = delivery} ->
        notice = delivery.intent.notification

        {status, reason} =
          cond do
            not current_generation?(args, notice) -> {"canceled", "feature_disabled"}
            not Notifications.current_source?(notice, :send) -> {"canceled", "source_inactive"}
            true -> send_delivery(delivery, notice)
          end

        Repo.update_all(
          from(d in NativeDelivery,
            where: d.id == ^delivery.id and d.status == "inflight"
          ),
          set: [status: status, last_error: reason]
        )

        Dispatch.finalize_native(delivery.intent_id)
        :ok

      {:ok, nil} ->
        finalize_if_present(id)

      {:error, :disabled} ->
        finalize_if_present(id)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp claim(id, job_id) do
    row =
      Repo.one(
        from d in NativeDelivery,
          where: d.id == ^id and d.status == "queued" and d.job_id == ^job_id,
          lock: "FOR UPDATE",
          preload: [intent: :notification]
      )

    if row do
      notice = row.intent.notification

      cond do
        row.intent.status != "queued" ->
          nil

        not Notifications.current_source?(notice, :send) ->
          Repo.update!(
            Ecto.Changeset.change(row, status: "canceled", last_error: "source_inactive")
          )

          nil

        is_nil(Devices.for_session(row.session_id, notice.client_id)) ->
          Repo.update!(
            Ecto.Changeset.change(row, status: "skipped", last_error: "device_unavailable")
          )

          nil

        true ->
          claim_frequency(row, notice)
      end
    end
  end

  defp claim_frequency(row, notice) do
    result =
      if notice.source_feature == "marketing_policies",
        do: MarketingPushLimiter.claim(row.intent_id, notice.client_id),
        else: :reserved

    case result do
      :reserved ->
        Repo.update!(Ecto.Changeset.change(row, status: "inflight"))

      :stale ->
        Repo.update!(
          Ecto.Changeset.change(row, status: "skipped", last_error: "stale_reservation")
        )

        nil

      :limited ->
        Repo.update_all(
          from(d in NativeDelivery,
            where: d.intent_id == ^row.intent_id and d.status == "queued"
          ),
          set: [status: "skipped", last_error: "frequency_limit"]
        )

        Repo.update!(
          Ecto.Changeset.change(row.intent, status: "skipped", last_error: "frequency_limit")
        )

        nil
    end
  end

  defp send_delivery(delivery, notice) do
    case Devices.for_session(delivery.session_id, notice.client_id) do
      nil ->
        {"skipped", "device_unavailable"}

      device ->
        device = Repo.preload(device, session: :app)
        app = device.session.app

        data = %{
          "notification_id" => notice.id,
          "url" => "https://#{app.links_domain}/mobile/campaign/#{notice.id}",
          "type" => "marketing",
          "session_id" => delivery.session_id
        }

        case Rustore.send(device, data) do
          :accepted ->
            {"accepted", nil}

          :unregistered ->
            Devices.invalidate(device)
            {"skipped", "device_unregistered"}

          :unavailable ->
            {"skipped", "provider_unconfigured"}

          :rejected ->
            {"skipped", "provider_rejected"}

          :rate_limited ->
            {"unknown", "provider_rate_limited"}

          _ ->
            {"unknown", "push_result_unknown"}
        end
    end
  end

  defp finalize_if_present(id) do
    case Repo.get(NativeDelivery, id) do
      nil -> :ok
      delivery -> Dispatch.finalize_native(delivery.intent_id)
    end
  end

  defp current_generation?(args, notice) do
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
