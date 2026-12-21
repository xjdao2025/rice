defmodule RiceWeb.Api.Admin.PointBalanceReadTest do
  use Rice.DataCase, async: true
  alias Rice.{Repo, Tsid}
  alias Rice.Points.{Point, Balance, WalletAccounts}

  test "admin users and nodes use migrated defaults rather than cleared legacy columns" do
    user = user_fixture()
    node = node_fixture(%{user_id: user.id})
    point = Repo.insert!(%Point{issuer_community_id: Tsid.generate(), code: "RICE"})
    {:ok, wallet} = WalletAccounts.ensure_recipient(point.id, user.id)
    {:ok, node_wallet} = WalletAccounts.ensure_recipient(point.id, {:node, node.id})
    Repo.update_all(from(b in Balance, where: b.account_id == ^wallet.id), set: [available: 666])

    Repo.update_all(from(b in Balance, where: b.account_id == ^node_wallet.id),
      set: [available: 123, held: 7]
    )

    Repo.query!("INSERT INTO point_legacy_cutover (point_id) VALUES ($1)", [point.id])
    {:ok, extra} = WalletAccounts.create(point.id, user.id, "Shop", "business")
    Repo.update_all(from(b in Balance, where: b.account_id == ^extra.id), set: [available: 999])
    loaded = Repo.preload(node, [:logo, user: :avatar])
    assert RiceWeb.Api.NodeJSON.owner_balances([loaded]) == %{user.id => {666, 0}}
    user = Repo.preload(user, :avatar)
    assert Rice.Grains.balances(user) == {666, 0}
    assert RiceWeb.Api.Admin.UserJSON.data(user).grain_balance == 666
    assert Rice.Community.node_grain_balances([user.id]) == %{user.id => 123}

    assert RiceWeb.Api.Admin.NodeJSON.data(Repo.preload(node, [:logo, user: :avatar])).grain_balance ==
             123
  end
end
