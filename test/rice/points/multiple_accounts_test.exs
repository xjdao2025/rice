defmodule Rice.Points.MultipleAccountsTest do
  use Rice.DataCase, async: true

  alias Rice.{Points, Repo, Tsid}
  alias Rice.Points.{Account, Balance, Point, WalletAccounts}

  test "business wallets preserve default resolution and isolate balances atomically" do
    user = user_fixture()
    recipient = user_fixture()
    point = Repo.insert!(%Point{issuer_community_id: Tsid.generate(), code: "MULTI"})
    {:ok, shop} = WalletAccounts.create(point.id, user.id, "Shop", "business")
    {:ok, cafe} = WalletAccounts.create(point.id, user.id, "Cafe", "business")
    {:ok, personal} = WalletAccounts.fetch(point.id, user.id)
    {:ok, target} = WalletAccounts.ensure_recipient(point.id, recipient.id)
    assert length(Enum.uniq([shop.id, cafe.id, personal.id])) == 3
    assert personal.purpose == "personal"
    assert {:ok, ^personal} = WalletAccounts.ensure_recipient(point.id, user.id)

    Repo.update_all(from(b in Balance, where: b.account_id == ^personal.id),
      set: [available: 100]
    )

    request = %{
      payer_account_id: shop.id,
      actor_id: user.id,
      idempotency_key: Tsid.generate(),
      recipients: [%{account_id: target.id, amount: 1}]
    }

    assert {:error, :insufficient_balance} = Points.transfer(request)
    assert Repo.get_by!(Balance, account_id: personal.id).available == 100
    assert Repo.get_by!(Balance, account_id: shop.id).available == 0
    assert Repo.get_by!(Balance, account_id: target.id).available == 0

    Repo.update_all(from(b in Balance, where: b.account_id == ^shop.id), set: [available: 5])
    assert {:ok, tx} = Points.transfer(request)
    assert {:ok, replay} = Points.transfer(request)
    assert tx.id == replay.id
    assert Repo.get_by!(Balance, account_id: shop.id).available == 4
    assert Repo.get_by!(Balance, account_id: cafe.id).available == 0
    assert Repo.get_by!(Balance, account_id: target.id).available == 1
  end

  test "ineligible owner cannot provision extra wallets" do
    point = Repo.insert!(%Point{issuer_community_id: Tsid.generate(), code: "BLOCK"})

    assert {:error, :recipient_not_found} =
             WalletAccounts.create(point.id, Tsid.generate(), "Shop", "business")

    refute Repo.exists?(from a in Account, where: a.point_id == ^point.id)
  end
end
