defmodule Rice.Points.FaucetsTest do
  use Rice.DataCase
  alias Rice.Points.{Balance, Faucets, Point, WalletAccounts}

  test "funded app owns an isolated budget and replays a claim after exhaustion" do
    owner = user_fixture()
    recipient = user_fixture()
    point = Repo.insert!(%Point{issuer_community_id: Rice.Tsid.generate(), code: "DEMO"})
    {:ok, payer} = WalletAccounts.ensure_recipient(point.id, owner.id)

    attrs = %{
      "name" => "Point Demo Faucet",
      "point_id" => point.id,
      "budget" => 1000,
      "amount" => 10
    }

    assert {:error, :insufficient_balance} = Faucets.register(owner.id, attrs)
    assert Faucets.apps(owner.id) == []
    Repo.update_all(from(b in Balance, where: b.account_id == ^payer.id), set: [available: 1000])
    assert {:ok, app} = Faucets.register(owner.id, attrs)
    assert Repo.get_by!(Balance, account_id: payer.id).available == 0
    assert Repo.get_by!(Balance, account_id: app.wallet_id).available == 1000
    assert {:error, :already_registered} = Faucets.register(owner.id, attrs)
    assert {:error, :invalid_credential} = Faucets.claim(app.id, "wrong", recipient.id)
    assert {:ok, receipt} = Faucets.claim(app.id, app.credential, recipient.id)
    assert {:error, :not_found} = Faucets.manage(recipient.id, app.id, :rotate)
    assert {:ok, %{credential: key}} = Faucets.manage(owner.id, app.id, :rotate)
    assert {:error, :invalid_credential} = Faucets.claim(app.id, app.credential, recipient.id)

    for _ <- 2..100 do
      assert {:ok, _} = Faucets.claim(app.id, key, user_fixture().id)
    end

    assert {:error, :budget_exhausted} = Faucets.claim(app.id, key, user_fixture().id)
    assert {:ok, ^receipt} = Faucets.claim(app.id, key, recipient.id)
    assert Repo.get_by!(Balance, account_id: app.wallet_id).available == 0
    assert [%{distributed: 1000}] = Faucets.apps(owner.id)
    assert {:ok, _} = Faucets.manage(owner.id, app.id, :pause)
    assert {:error, :invalid_credential} = Faucets.claim(app.id, key, recipient.id)
  end
end
