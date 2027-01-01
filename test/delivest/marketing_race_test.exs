defmodule Delivest.MarketingRaceTest do
  use ExUnit.Case, async: false
  import Delivest.Factory
  import Ecto.Query

  alias Delivest.{CompletionLock, Features, Marketing, Repo}
  alias Delivest.Background.Schedule
  alias Delivest.Events.Event
  alias Delivest.Marketing.{Issue, Policy}
  alias Delivest.Oms.{Cart, Order, OrderTransition, Orders}
  alias Delivest.Promo.PromoCode
  alias Delivest.Segments.Segment

  setup do
    fixture =
      unboxed(fn ->
        baseline_schedule_ids =
          Repo.all(from s in Schedule, where: s.scope_key == "franchise", select: s.id)

        assert baseline_schedule_ids == []

        refute Repo.exists?(
                 from g in Delivest.Features.Gate,
                   where:
                     g.scope_key == "franchise" and g.enabled == true and
                       g.feature in ["marketing_policies", "segments", "notifications"]
               )

        branch = insert(:branch, is_active: true)
        client = insert(:client)
        {:ok, _} = Features.configure("marketing_policies", :franchise, true, actor: "race")

        {:ok, _} =
          Features.configure("marketing_policies", {:branch, branch.id}, true, actor: "race")

        promotion = insert_promotion(branch.id, kind: :personal_code, rules: "then discount 10%")
        segment = Repo.insert!(%Segment{name: "Race audience", kind: :manual, scope: :branches})

        {:ok, _} =
          Repo.transaction(fn ->
            Delivest.Relations.Links.attach!(Repo, :segment_manual_members, segment.id, [
              client.id
            ])
          end)

        {order, cart} = order(branch.id, client.id, :completed, 31)
        {fresh, fresh_cart} = order(branch.id, client.id, :created, 0)

        policy =
          Repo.insert!(%Policy{
            id: control_policy_id(client.id),
            name: "Race policy",
            segment_id: segment.id,
            scope: :branches,
            reward_branch_id: branch.id,
            promotion_id: promotion.id,
            inactivity_days: 30,
            reward_ttl_days: 14,
            attribution_days: 7,
            status: :active,
            message_title: "Return",
            message_body: "Offer"
          })

        {:ok, _} =
          Repo.transaction(fn ->
            Delivest.Relations.Links.attach!(Repo, :marketing_policy_branches, policy.id, [
              branch.id
            ])
          end)

        {:ok, generation} = Features.snapshot("marketing_policies", :franchise)
        schedule = Repo.get_by!(Schedule, kind: "marketing.evaluate", scope_key: "franchise")

        job =
          Repo.insert!(%Oban.Job{
            worker: "Delivest.Background.Runner",
            queue: "background",
            args: %{"kind" => "marketing.evaluate"},
            state: "executing",
            max_attempts: 1
          })

        Repo.update!(Ecto.Changeset.change(schedule, running: true, current_job_id: job.id))

        context = %{
          feature: "marketing_policies",
          scope: :franchise,
          generation: generation,
          schedule_id: schedule.id,
          job_id: job.id
        }

        %{
          branch: branch,
          client: client,
          order: order,
          cart: cart,
          fresh: fresh,
          fresh_cart: fresh_cart,
          promotion: promotion,
          segment: segment,
          job: job,
          policy: policy,
          schedule: schedule,
          baseline_schedule_ids: baseline_schedule_ids,
          context: context
        }
      end)

    on_exit(fn ->
      unboxed(fn ->
        Repo.delete_all(
          from n in Delivest.Notifications.Notification,
            where: n.branch_id == ^fixture.branch.id
        )

        Repo.delete_all(from c in PromoCode, where: c.promotion_id == ^fixture.promotion.id)
        Repo.delete_all(from i in Issue, where: i.policy_id == ^fixture.policy.id)

        {policy_id, client_id} =
          {Ecto.UUID.dump!(fixture.policy.id), Ecto.UUID.dump!(fixture.client.id)}

        Repo.query!(
          "DELETE FROM marketing_experiment_assignments WHERE policy_id = $1 AND client_id = $2",
          [policy_id, client_id]
        )

        order_events =
          Repo.all(
            from e in Event,
              where:
                e.aggregate_type == "order" and
                  e.aggregate_id in ^[fixture.order.id, fixture.fresh.id]
          )

        event_ids = Enum.map(order_events, & &1.id)

        Repo.delete_all(
          from j in Oban.Job,
            where: fragment("?->>'event_id'", j.args) in ^event_ids
        )

        Repo.delete_all(
          from d in Delivest.Events.Delivery,
            where: d.event_id in ^event_ids
        )

        Repo.delete_all(
          from e in Event,
            where: e.id in ^event_ids
        )

        Repo.delete_all(
          from a in Delivest.Audit.Event,
            where: a.subject_id == ^fixture.fresh.id
        )

        Repo.query!(
          "DELETE FROM event_sequences WHERE aggregate_type = 'order' AND aggregate_id = ANY($1)",
          [[Ecto.UUID.dump!(fixture.order.id), Ecto.UUID.dump!(fixture.fresh.id)]]
        )

        Repo.delete_all(
          from t in OrderTransition,
            where: t.order_id in ^[fixture.order.id, fixture.fresh.id]
        )

        Repo.delete!(fixture.order)
        Repo.delete!(fixture.fresh)
        Repo.delete!(fixture.cart)
        Repo.delete!(fixture.fresh_cart)

        {:ok, _} =
          Repo.transaction(fn ->
            Delivest.Relations.Links.replace!(
              Repo,
              :marketing_policy_branches,
              fixture.policy.id,
              []
            )
          end)

        Repo.delete!(fixture.policy)

        {:ok, _} =
          Repo.transaction(fn ->
            Delivest.Relations.Links.replace!(
              Repo,
              :segment_manual_members,
              fixture.segment.id,
              []
            )
          end)

        Repo.delete!(fixture.segment)
        Repo.delete!(fixture.promotion)
        Repo.delete_all(from j in Oban.Job, where: j.id == ^fixture.job.id)

        Repo.delete_all(
          from s in Schedule,
            where: s.scope_key == ^("branch:" <> fixture.branch.id)
        )

        Repo.delete_all(
          from g in Delivest.Features.Gate,
            where: g.scope_key == ^("branch:" <> fixture.branch.id)
        )

        Repo.delete!(fixture.client)
        Repo.delete!(fixture.branch)

        {:ok, _} =
          Features.configure("marketing_policies", :franchise, false, actor: "race-cleanup")

        {:ok, _} = Features.configure("segments", :franchise, false, actor: "race-cleanup")
        {:ok, _} = Features.configure("notifications", :franchise, false, actor: "race-cleanup")

        refute Repo.exists?(from s in Schedule, where: s.id == ^fixture.schedule.id)

        assert Repo.all(from s in Schedule, where: s.scope_key == "franchise", select: s.id)
               |> Enum.sort() ==
                 fixture.baseline_schedule_ids
      end)
    end)

    {:ok, fixture}
  end

  test "two independent connections grant exactly one issue, code and notice", ctx do
    tasks =
      for _ <- 1..2,
          do:
            Task.async(fn ->
              unboxed(fn -> Marketing.issue(ctx.policy, ctx.client.id, ctx.context) end)
            end)

    results = Enum.map(tasks, &Task.await(&1, 10_000))
    assert Enum.count(results, &match?({:ok, %Issue{}}, &1)) == 1
    assert Enum.count(results, &(&1 in [{:ok, :skipped}, {:error, :already_issued}])) == 1

    unboxed(fn ->
      assert Repo.aggregate(from(i in Issue, where: i.policy_id == ^ctx.policy.id), :count) == 1

      assert Repo.aggregate(
               from(c in PromoCode, where: c.promotion_id == ^ctx.policy.promotion_id),
               :count
             ) == 1

      assert Repo.aggregate(
               from(n in Delivest.Notifications.Notification,
                 where: n.client_id == ^ctx.client.id
               ),
               :count
             ) == 1
    end)
  end

  test "completed order wins client lock before reward grant", ctx do
    parent = self()

    completing =
      Task.async(fn ->
        unboxed(fn ->
          Orders.advance_order(ctx.fresh, :completed, :system,
            settle_on_completion: false,
            precondition: fn _repo, _locked ->
              CompletionLock.lock(ctx.client.id)
              send(parent, {:completion_locked, self()})
              await_release(:release_completion)
              {:ok, :ready}
            end
          )
        end)
      end)

    assert_receive {:completion_locked, completion_pid}, 5_000

    granting =
      Task.async(fn ->
        send(parent, :grant_started)
        unboxed(fn -> Marketing.issue(ctx.policy, ctx.client.id, ctx.context) end)
      end)

    assert_receive :grant_started
    assert Task.yield(granting, 100) == nil

    unboxed(fn ->
      refute Repo.exists?(from i in Issue, where: i.policy_id == ^ctx.policy.id)
    end)

    send(completion_pid, :release_completion)
    assert {:ok, _} = Task.await(completing, 10_000)
    assert {:ok, :skipped} = Task.await(granting, 10_000)

    unboxed(fn ->
      refute Repo.exists?(from i in Issue, where: i.policy_id == ^ctx.policy.id)
      assert Repo.get!(Order, ctx.fresh.id).status == :completed

      assert Repo.aggregate(
               from(t in OrderTransition, where: t.order_id == ^ctx.fresh.id),
               :count
             ) > 0
    end)
  end

  test "reward grant wins client lock before completed order", ctx do
    parent = self()

    granting =
      Task.async(fn ->
        unboxed(fn ->
          Repo.transaction(fn ->
            CompletionLock.lock(ctx.client.id)
            assert {:ok, %Issue{}} = Marketing.issue(ctx.policy, ctx.client.id, ctx.context)
            send(parent, {:grant_locked, self()})
            await_release(:release_grant)
          end)
        end)
      end)

    assert_receive {:grant_locked, grant_pid}, 5_000

    completing =
      Task.async(fn ->
        send(parent, :completion_started)

        unboxed(fn ->
          Orders.advance_order(ctx.fresh, :completed, :system, settle_on_completion: false)
        end)
      end)

    assert_receive :completion_started, 5_000
    assert Task.yield(completing, 100) == nil

    send(grant_pid, :release_grant)
    assert {:ok, _} = Task.await(granting, 10_000)
    assert {:ok, %Order{status: :completed}} = Task.await(completing, 10_000)

    unboxed(fn ->
      assert Repo.aggregate(from(i in Issue, where: i.policy_id == ^ctx.policy.id), :count) == 1
      assert Repo.get!(Order, ctx.fresh.id).status == :completed

      assert Repo.aggregate(
               from(t in OrderTransition, where: t.order_id == ^ctx.fresh.id),
               :count
             ) > 0
    end)
  end

  test "control assignment survives completed order after grant wins lock", ctx do
    policy =
      unboxed(fn ->
        ctx.policy
        |> Ecto.Changeset.change(experiment_mode: :offer, holdout_percent: 50)
        |> Repo.update!()
      end)

    parent = self()

    granting =
      Task.async(fn ->
        unboxed(fn ->
          Repo.transaction(fn ->
            CompletionLock.lock(ctx.client.id)
            assert {:ok, :control} = Marketing.issue(policy, ctx.client.id, ctx.context)
            send(parent, {:control_locked, self()})
            await_release(:release_control)
          end)
        end)
      end)

    assert_receive {:control_locked, control_pid}, 5_000

    completing =
      Task.async(fn ->
        send(parent, :completion_started)

        unboxed(fn ->
          Orders.advance_order(ctx.fresh, :completed, :system, settle_on_completion: false)
        end)
      end)

    assert_receive :completion_started, 5_000
    assert Task.yield(completing, 100) == nil

    send(control_pid, :release_control)
    assert {:ok, _} = Task.await(granting, 10_000)
    assert {:ok, %Order{status: :completed}} = Task.await(completing, 10_000)

    unboxed(fn ->
      assert [["control"]] =
               Repo.query!(
                 "SELECT arm FROM marketing_experiment_assignments WHERE policy_id = $1 AND client_id = $2",
                 [Ecto.UUID.dump!(policy.id), Ecto.UUID.dump!(ctx.client.id)]
               ).rows

      refute Repo.exists?(from i in Issue, where: i.policy_id == ^policy.id)
      refute Repo.exists?(from c in PromoCode, where: c.promotion_id == ^policy.promotion_id)
      assert Repo.get!(Order, ctx.fresh.id).status == :completed
    end)
  end

  defp await_release(message) do
    receive do
      ^message -> :ok
    after
      5_000 -> raise "race barrier timed out"
    end
  end

  defp control_policy_id(client_id) do
    Enum.find_value(1..20, fn _ ->
      id = Ecto.UUID.generate()
      <<bucket::unsigned-big-32, _::binary>> = :crypto.hash(:sha256, id <> ":" <> client_id)
      if rem(bucket, 100) < 50, do: id
    end) || raise "could not generate a control policy id"
  end

  defp order(branch_id, client_id, status, days_ago) do
    cart = Repo.insert!(%Cart{branch_id: branch_id, client_id: client_id})

    order =
      Repo.insert!(%Order{
        branch_id: branch_id,
        client_id: client_id,
        cart_id: cart.id,
        number: "R-#{Ecto.UUID.generate()}",
        daily_number: :erlang.unique_integer([:positive]),
        business_date: Date.utc_today(),
        status: status,
        total_amount: 100
      })

    if status == :completed do
      Repo.insert!(%OrderTransition{
        order_id: order.id,
        from: :created,
        to: :completed,
        source: :staff,
        inserted_at: DateTime.add(DateTime.utc_now(:microsecond), -days_ago * 86_400, :second)
      })
    end

    {order, cart}
  end

  defp unboxed(fun), do: Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fun)
end
