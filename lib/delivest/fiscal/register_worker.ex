defmodule Delivest.Fiscal.RegisterWorker do
  use Oban.Worker, queue: :fiscal, max_attempts: 8, unique: [period: 300, fields: [:args]]

  require Logger

  alias Delivest.Fiscal
  alias Delivest.Fiscal.Receipt
  alias Delivest.Integrations.StaffAccess

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: min(attempt * attempt * 15, 1800)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"receipt_id" => id} = args, attempt: attempt, max_attempts: max}) do
    if StaffAccess.allowed?(:atol),
      do: perform_enabled(id, Map.get(args, "retry", 0), attempt, max),
      else: {:snooze, 300}
  end

  defp perform_enabled(id, generation, attempt, max) do
    case Fiscal.get(id) do
      %Receipt{status: :pending, retries: ^generation} = receipt ->
        receipt |> Fiscal.register() |> handle(receipt, attempt, max)

      _ ->
        :ok
    end
  end

  defp handle({:ok, _receipt}, _receipt_before, _attempt, _max), do: :ok

  defp handle({:error, reason} = error, receipt, attempt, max) do
    message = describe(reason)
    Logger.error("fiscal receipt #{receipt.id} attempt #{attempt}/#{max} failed: #{message}")

    case Fiscal.classify_error(receipt, reason) do
      {:snooze, seconds} ->
        Fiscal.registration_error(receipt, :pending, message, attempt)
        {:snooze, seconds}

      :retry when attempt < max ->
        Fiscal.registration_error(receipt, :pending, message, attempt)
        error

      _final ->
        Fiscal.registration_error(receipt, :fail, message, attempt)
        {:cancel, reason}
    end
  end

  defp describe({_provider, code, text}) when is_binary(text), do: "#{code}: #{text}"
  defp describe(reason), do: inspect(reason)
end
