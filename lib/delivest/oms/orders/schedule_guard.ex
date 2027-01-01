defmodule Delivest.Oms.Orders.ScheduleGuard do
  @moduledoc """
  Server-side check of a customer's requested preparation time.

  Staff, POS and external channel orders keep their own contracts; only the
  public storefront path is checked here. The schedule is read in the branch
  timezone and supports over-midnight windows and date exceptions.
  """

  alias Delivest.{Identity, Intake, LocalTime}
  alias Delivest.Identity.Branch.{BranchInfo, FulfillmentSettings}

  @days ~w(monday tuesday wednesday thursday friday saturday sunday)

  @spec check(term(), term(), keyword()) :: :ok | {:error, term()}
  def check(branch_id, cook_by, opts \\ []) do
    with {:ok, _at} <- validate(branch_id, cook_by, opts), do: :ok
  end

  @spec validate(term(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  def validate(branch_id, cook_by, opts) do
    if guarded?(opts) do
      do_check(branch_id, cook_by, opts[:now] || DateTime.utc_now(), opts[:lead_minutes] || 0)
    else
      {:ok, cook_by}
    end
  end

  @doc "First selectable local minute per date and fulfillment method, using the given lead times."
  @spec preorder_dates(BranchInfo.t() | nil, DateTime.t(), keyword(non_neg_integer())) ::
          [{Date.t(), keyword(DateTime.t())}]
  def preorder_dates(info, now, leads) do
    settings = fulfillment(info)

    if leads != [] and settings.preorder_days in 0..30 and
         preorders_can_be_placed?(settings, info, now) do
      available_dates(info, now, settings.preorder_days, leads)
    else
      []
    end
  end

  @doc "Next physical opening after a closed branch, up to the requested preparation time."
  def next_opening(info, now, cook_by) do
    if DateTime.after?(cook_by, now) do
      windows(info, now, cook_by, :physical)
      |> continuous()
      |> Enum.reverse()
      |> Enum.find_value(fn {opens_at, closes_at, _} ->
        if DateTime.after?(opens_at, now) and DateTime.before?(opens_at, cook_by) and
             DateTime.after?(closes_at, opens_at),
           do: opens_at
      end)
    end
  end

  def physical_open?(info, now),
    do: Enum.any?(windows(info, now, now, :physical), &in_window?(&1, now))

  def ordering_open?(info, now), do: check_time(info, nil, now, 0) == {:ok, nil}

  defp guarded?(opts) do
    Keyword.get(opts, :source, "app") == "app" and
      is_nil(Keyword.get(opts, :channel)) and is_nil(Keyword.get(opts, :crm))
  end

  defp do_check(branch_id, cook_by, now, lead_minutes) do
    case Identity.get_branch(branch_id, preload: [:info]) do
      {:ok, branch} ->
        case Intake.status(branch_id) do
          %{mode: :paused} = status -> {:error, {:branch_paused, status}}
          _ -> check_time(branch.info, cook_by, now, lead_minutes)
        end

      _ ->
        # The branch is validated by the cart and the public controller. A
        # missing record must not turn into a schedule error here.
        {:ok, cook_by}
    end
  end

  defp check_time(info, cook_by, now, lead_minutes) when cook_by in [nil, ""] do
    minute = minute_start(now)

    start =
      if lead_minutes > 0 and DateTime.after?(now, minute),
        do: DateTime.add(minute, 1, :minute),
        else: now

    eta = DateTime.add(start, lead_minutes, :minute)
    windows = windows(info, now, eta)

    if Enum.any?(windows, &(elem(&1, 2) and in_window?(&1, now))) or
         Enum.any?(continuous(windows), &(in_window?(&1, now) and in_window?(&1, eta))),
       do: {:ok, nil},
       else: {:error, :branch_closed}
  end

  defp check_time(info, cook_by, now, lead_minutes) do
    case LocalTime.parse(cook_by, info, :reject) do
      %DateTime{} = at ->
        cond do
          DateTime.compare(at, now) != :gt -> {:error, :cook_by_in_past}
          not preorder_allowed?(info, now, at) -> {:error, :preorder_unavailable}
          true -> with :ok <- check_slot(info, now, at, lead_minutes), do: {:ok, at}
        end

      {:error, :nonexistent_local_time} ->
        {:error, :cook_by_outside_hours}

      _ ->
        {:error, :cook_by_in_past}
    end
  end

  defp check_slot(info, now, at, lead_minutes) do
    case Enum.find(continuous(windows(info, now, at)), &in_window?(&1, at)) do
      nil ->
        {:error, :cook_by_outside_hours}

      {opens_at, _closes_at, _explicit_cutoff} ->
        earliest = earliest_slot(opens_at, now, lead_minutes)

        if DateTime.compare(at, earliest) == :lt,
          do: {:error, :preorder_unavailable},
          else: :ok
    end
  end

  defp preorder_allowed?(info, now, at) do
    settings = fulfillment(info)
    zone = LocalTime.timezone(info)

    Date.diff(local_date(at, zone), local_date(now, zone)) <= settings.preorder_days and
      preorders_can_be_placed?(settings, info, now)
  end

  defp fulfillment(info), do: (info && info.fulfillment) || %FulfillmentSettings{}

  defp preorders_can_be_placed?(settings, info, now) do
    settings.preorder_enabled and
      (settings.preorder_when_closed or Enum.any?(windows(info, now, now), &in_window?(&1, now)))
  end

  defp earliest_slot(opens_at, now, lead_minutes) do
    opens_at
    |> later(now)
    |> DateTime.add(lead_minutes, :minute)
  end

  defp available_dates(info, now, days, leads) do
    zone = LocalTime.timezone(info)
    today = local_date(now, zone)
    last = Date.add(today, days)
    intervals = info |> windows(now, boundary(last, 0, zone)) |> continuous() |> Enum.reverse()

    for day <- Date.range(today, last),
        day_start = boundary(day, 0, zone),
        next_day = boundary(day, 24 * 60, zone),
        slots = available_slots(intervals, day_start, next_day, now, leads, zone),
        slots != [],
        do: {day, slots}
  end

  defp available_slots(intervals, day_start, next_day, now, leads, zone) do
    intervals =
      Enum.filter(intervals, fn {opens_at, closes_at, _cutoff} ->
        DateTime.before?(opens_at, next_day) and DateTime.after?(closes_at, day_start)
      end)

    next_minute = DateTime.add(minute_start(now), 1, :minute)
    day_earliest = later(day_start, next_minute)

    for {method, minutes} <- leads,
        first =
          Enum.find_value(intervals, fn {opens_at, closes_at, _cutoff} ->
            first =
              opens_at |> earliest_slot(now, minutes) |> later(day_earliest) |> ceil_minute()

            limit = if DateTime.before?(closes_at, next_day), do: closes_at, else: next_day
            first_local_minute(first, limit, zone)
          end),
        not is_nil(first),
        do: {method, first}
  end

  defp first_local_minute(at, limit, zone) do
    if DateTime.before?(at, limit) do
      local = DateTime.shift_zone!(at, zone)
      selected = local |> DateTime.to_naive() |> LocalTime.naive_to_utc(zone)

      # The storefront sends local minutes without offsets. The second occurrence is not selectable.
      if DateTime.compare(selected, at) == :eq,
        do: local,
        else: first_local_minute(DateTime.add(at, 1, :minute), limit, zone)
    end
  end

  defp ceil_minute(at) do
    minute = minute_start(at)
    if DateTime.after?(at, minute), do: DateTime.add(minute, 1, :minute), else: minute
  end

  defp minute_start(at), do: %{DateTime.truncate(at, :second) | second: 0}
  defp later(a, b), do: if(DateTime.after?(a, b), do: a, else: b)

  defp windows(info, from, to, kind \\ :ordering) do
    zone = LocalTime.timezone(info)
    hours = non_empty(info && info.working_hours)
    special = non_empty(info && info.special_hours)
    yesterday = from |> local_date(zone) |> Date.add(-1)

    for day <- Date.range(yesterday, local_date(to, zone)),
        {open, close, explicit_cutoff} <- [work_window(day, hours, special, kind)] do
      close = if close <= open, do: close + 24 * 60, else: close
      {boundary(day, open, zone), boundary(day, close, zone), explicit_cutoff}
    end
  end

  defp continuous(windows) do
    Enum.reduce(windows, [], fn
      {opens_at, closes_at, _cutoff} = window,
      [{previous_open, previous_close, _} | rest] = acc ->
        if DateTime.compare(opens_at, previous_close) in [:lt, :eq] do
          close =
            if DateTime.compare(closes_at, previous_close) == :gt,
              do: closes_at,
              else: previous_close

          [{previous_open, close, false} | rest]
        else
          [window | acc]
        end

      window, [] ->
        [window]
    end)
  end

  defp local_date(datetime, zone),
    do: datetime |> DateTime.shift_zone!(zone) |> DateTime.to_date()

  defp boundary(day, minutes, zone) do
    date = Date.add(day, div(minutes, 24 * 60))
    time = Time.new!(rem(div(minutes, 60), 24), rem(minutes, 60), 0)
    date |> NaiveDateTime.new!(time) |> LocalTime.naive_to_utc(zone)
  end

  defp non_empty(map) when is_map(map) and map_size(map) > 0, do: map
  defp non_empty(_map), do: nil

  defp work_window(day, hours, special, kind) do
    exception = special && Map.get(special, Date.to_iso8601(day))
    schedule = exception || (hours && Map.get(hours, day_key(day)))

    cond do
      is_nil(schedule) and is_nil(hours) ->
        {0, 24 * 60, false}

      is_nil(schedule) ->
        nil

      not enabled?(schedule) ->
        nil

      true ->
        explicit_cutoff = kind == :ordering and BranchInfo.order_cutoff?(schedule["order_until"])
        end_at = if explicit_cutoff, do: schedule["order_until"], else: schedule["close"]
        close = clock(end_at, 24 * 60)
        {clock(schedule["open"], 0), close, explicit_cutoff}
    end
  end

  defp in_window?({open, close, _explicit_cutoff}, at),
    do: DateTime.compare(at, open) in [:eq, :gt] and DateTime.compare(at, close) == :lt

  defp clock(value, default) when is_binary(value) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})/, value) do
      [_, hour, minute] -> String.to_integer(hour) * 60 + String.to_integer(minute)
      _ -> default
    end
  end

  defp clock(_value, default), do: default

  defp enabled?(%{"enabled" => value}), do: value in [true, "true"]
  defp enabled?(_schedule), do: false

  defp day_key(date), do: Enum.at(@days, Date.day_of_week(date) - 1)
end
