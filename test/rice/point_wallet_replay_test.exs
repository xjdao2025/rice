defmodule Rice.PointWalletReplayTest do
  use Rice.DataCase, async: false
  alias Rice.{Grains, Points, Tsid}
  alias Rice.Grains.Transfer

  alias Rice.Points.{
    Faucets,
    Issuers,
    LegacyCutover,
    LegacySnapshot,
    Payments,
    Queries,
    Transaction,
    WalletAccounts
  }

  setup do
    a = user_fixture()
    b = user_fixture()
    {:ok, _} = Grains.grant(a, 100)
    {:ok, p} = Issuers.bootstrap(Tsid.generate(), "replay", nil, 2, [a.id, b.id])
    {:ok, _} = LegacyCutover.activate(p.id)
    {:ok, x} = WalletAccounts.fetch(p.id, a.id)
    {:ok, y} = WalletAccounts.fetch(p.id, b.id)
    {:ok, %{a: a, b: b, p: p.id, x: x.id, y: y.id}}
  end

  defp ids(id) do
    {:ok, r} = LegacyCutover.rollback_report(id)
    Enum.map(r.transactions, & &1.id)
  end

  defp faucet(c, budget) do
    {:ok, f} =
      Faucets.register(c.a.id, %{
        "point_id" => c.p,
        "name" => "Rice faucet #{budget}",
        "budget" => budget,
        "amount" => 10
      })

    f
  end

  test "funding and claims retain the app and credit the recipient only once", c do
    f = faucet(c, 30)
    funding = Repo.get_by!(Transaction, point_id: c.p, idempotency_key: "fund:" <> f.id)
    assert funding.source_app_id == f.id
    assert {:ok, receipt} = Faucets.claim(f.id, f.credential, c.b.id)
    assert {:ok, ^receipt} = Faucets.claim(f.id, f.credential, c.b.id)
    assert Repo.get!(Transaction, receipt.transaction_id).source_app_id == f.id
    assert [%{distributed: 10}] = Faucets.apps(c.a.id)

    request = %{
      payer_account_id: f.wallet_id,
      actor_id: c.a.id,
      source_app_id: f.id,
      idempotency_key: "claim:" <> c.b.id,
      recipients: [%{account_id: c.y, amount: 10}]
    }

    assert {:ok, replay} = Points.transfer(request)
    assert replay.id == receipt.transaction_id

    assert {:error, :idempotency_conflict} =
             Points.transfer(%{request | source_app_id: Tsid.generate()})

    assert {:error, :idempotency_conflict} = Points.transfer(Map.delete(request, :source_app_id))
    assert {:error, :invalid_transfer} = Points.transfer(%{request | source_app_id: "bad"})

    for {account, expected} <- [{c.x, 70}, {f.wallet_id, 20}, {c.y, 10}] do
      assert Repo.get_by!(Points.Balance, account_id: account).available == expected
    end

    assert {:ok, %{ok?: true, issued: 100}} = Queries.reconcile(c.p)
  end

  test "pre-attribution faucet records replay with wallet and claim evidence", c do
    f = faucet(c, 30)
    {:ok, receipt} = Faucets.claim(f.id, f.credential, c.b.id)

    assert {2, _} =
             Repo.update_all(from(t in Transaction, where: t.source_app_id == ^f.id),
               set: [source_app_id: nil]
             )

    assert {:ok, ^receipt} = Faucets.claim(f.id, f.credential, c.b.id)
    assert {:ok, :rolled_back} = LegacyCutover.rollback_with_replay(c.p, ids(c.p))
    assert {70, 20} == Grains.balances(Repo.reload!(c.a))
    assert {10, 0} == Grains.balances(Repo.reload!(c.b))
    assert LegacySnapshot.audit().ok?
  end

  test "application transfers and remaining-budget refund replay together", c do
    {:ok, f} =
      Points.AppWallets.register(c.a.id, %{"name" => "packet", "point_id" => c.p, "budget" => 30})

    {:ok, _} =
      Points.AppWallets.transfer(f.wallet_id, f.credential, %{
        "recipient_id" => c.b.id,
        "amount" => 7,
        "idempotency_key" => "checkin"
      })

    assert {:ok, %{refunded: 23}} =
             Points.AppWallets.manage(f.wallet_id, {:key, f.credential}, :close)

    assert {:ok, :rolled_back} = LegacyCutover.rollback_with_replay(c.p, ids(c.p))
    assert {93, 0} == Grains.balances(Repo.reload!(c.a))
    assert {7, 0} == Grains.balances(Repo.reload!(c.b))
    assert LegacySnapshot.audit().ok?
  end

  test "mixed replay keeps budget frozen and retains wallet, claim and payment identities", c do
    f = faucet(c, 30)
    {:ok, claim} = Faucets.claim(f.id, f.credential, c.b.id)

    req = %{
      payer_account_id: c.x,
      actor_id: c.a.id,
      idempotency_key: "wallet-one",
      recipients: [%{account_id: c.y, amount: 3}],
      public_note: String.duplicate("米", 300)
    }

    {:ok, tx} = Points.transfer(req)
    {:ok, m} = Payments.register_app("test", c.x, "https://example.invalid/return")
    {:ok, o} = Payments.create(m.credential, "checkout", 10)
    reviewed = ids(c.p)
    {:ok, paid} = Payments.confirm(o.id, c.b.id)
    assert {:error, :rollback_report_stale} = LegacyCutover.rollback_with_replay(c.p, reviewed)
    assert {:ok, :rolled_back} = LegacyCutover.rollback_with_replay(c.p, ids(c.p))
    assert {77, 20} == Grains.balances(Repo.reload!(c.a))
    assert {3, 0} == Grains.balances(Repo.reload!(c.b))
    assert Repo.get!(Transfer, claim.transaction_id).amount == 10
    assert Repo.get!(Transfer, paid.transaction_id).subject_uri == "rice://payments/" <> o.id
    assert Repo.get!(Transfer, tx.id).request_id == "wallet-one"
    assert {:ok, ^claim} = Faucets.claim(f.id, f.credential, c.b.id)
    assert {:ok, ^paid} = Payments.confirm(o.id, c.b.id)
    assert {:ok, retry} = Points.transfer(req)
    assert retry.id == tx.id
    assert {:error, _} = Faucets.claim(f.id, f.credential, c.a.id)
    assert %{ok?: true, available: 80, frozen: 20} = LegacySnapshot.audit()
    assert {:ok, %{ok?: true, issued: 100}} = Queries.reconcile(c.p)
  end

  test "owner claim refunds the reserve and multiple apps do not duplicate personal funds", c do
    f = faucet(c, 10)
    faucet(c, 20)
    {:ok, _} = Faucets.claim(f.id, f.credential, c.a.id)
    assert {:ok, :rolled_back} = LegacyCutover.rollback_with_replay(c.p, ids(c.p))
    assert {80, 20} == Grains.balances(Repo.reload!(c.a))
    assert LegacySnapshot.audit().ok?
  end

  test "missing claim evidence rolls back the budget reserve", c do
    f = faucet(c, 10)
    {:ok, _} = Faucets.claim(f.id, f.credential, c.b.id)
    {1, _} = Repo.delete_all(from claim in "faucet_claims", where: claim.app_id == ^f.id)

    assert {:error, :unsupported_rollback_transaction} =
             LegacyCutover.rollback_with_replay(c.p, ids(c.p))

    assert LegacyCutover.point_id() == c.p
    assert Repo.reload!(c.a).grain_frozen_balance == 0
    refute Repo.get_by(Rice.Grains.Receipt, subject_uri: "rice://faucets/" <> f.id)
  end

  test "detached payment must not fall through to a wallet gift", c do
    {:ok, m} = Payments.register_app("test", c.y, "https://example.invalid/return")
    {:ok, o} = Payments.create(m.credential, "checkout", 10)
    {:ok, paid} = Payments.confirm(o.id, c.a.id)

    {1, _} =
      Repo.update_all(from(i in Rice.Points.PaymentIntent, where: i.id == ^o.id),
        set: [status: "pending", transaction_id: nil]
      )

    assert {:error, :unsupported_rollback_transaction} =
             LegacyCutover.rollback_with_replay(c.p, ids(c.p))

    assert LegacyCutover.point_id() == c.p
    refute Repo.get(Transfer, paid.transaction_id)
  end

  test "unregistered business transfer aborts the entire replay", c do
    {:ok, gift} = Grains.transfer(c.a, c.b, 1, request_id: "first")
    {:ok, w} = WalletAccounts.create(c.p, c.a.id, "other", "business")

    {:ok, _} =
      Points.transfer(%{
        payer_account_id: c.x,
        actor_id: c.a.id,
        idempotency_key: "fake",
        recipients: [%{account_id: w.id, amount: 10}]
      })

    assert {:error, :unsupported_rollback_transaction} =
             LegacyCutover.rollback_with_replay(c.p, ids(c.p))

    refute Repo.get(Transfer, gift.id)
    assert LegacyCutover.point_id() == c.p
    assert Repo.reload!(c.a).grain_balance == 100
  end
end
