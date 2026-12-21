defmodule RiceWeb.Api.PointAccountControllerTest do
  use RiceWeb.ConnCase, async: true
  alias Rice.{Repo, Tsid}
  alias Rice.Points.{Point, WalletAccounts}

  test "manage independent accounts, switch default, and reject cross-user changes", %{conn: conn} do
    {user, token} = user_with_token()
    {other, other_token} = user_with_token()
    point = Repo.insert!(%Point{issuer_community_id: Tsid.generate(), code: "MANAGE"})
    {:ok, personal} = WalletAccounts.ensure_recipient(point.id, user.id)
    authed = put_req_header(conn, "authorization", "Bearer " <> token)
    assert response(get(conn, "/api/point-accounts"), 401)

    shop =
      authed
      |> post("/api/point-accounts", %{point_id: point.id, name: "书店", purpose: "business"})
      |> json_response(201)

    shop_id = shop["data"]["id"]

    extra =
      authed
      |> post("/api/point-accounts", %{point_id: point.id, name: "日常", purpose: "personal"})
      |> json_response(201)

    extra_id = extra["data"]["id"]
    rows = authed |> get("/api/point-accounts") |> json_response(200) |> Map.fetch!("data")

    tx =
      Repo.insert!(%Rice.Points.Transaction{
        point_id: point.id,
        kind: "mint",
        idempotency_scope: shop_id,
        idempotency_key: Tsid.generate(),
        request_hash: "fixture"
      })

    Repo.insert!(%Rice.Points.Entry{
      point_id: point.id,
      transaction_id: tx.id,
      account_id: shop_id,
      bucket: "available",
      delta: 50
    })

    defaults = authed |> get("/api/point-wallets") |> json_response(200) |> Map.fetch!("data")
    assert length(defaults) == 1
    assert hd(defaults)["earned"] == "0"
    assert length(rows) == 3
    assert Enum.find(rows, &(&1["id"] == personal.id))["is_default"]
    assert Enum.find(rows, &(&1["id"] == shop_id))["available"] == "0"

    assert authed
           |> patch("/api/point-accounts/#{shop_id}", %{name: "社区书店", owner_id: other.id})
           |> json_response(200)

    assert authed
           |> put("/api/point-account-defaults/#{point.id}", %{account_id: shop_id})
           |> json_response(422)

    assert authed
           |> put("/api/point-account-defaults/#{point.id}", %{account_id: extra_id})
           |> json_response(200)

    assert {:ok, %{id: ^extra_id}} = WalletAccounts.fetch(point.id, user.id)
    foreign = put_req_header(conn, "authorization", "Bearer " <> other_token)

    assert foreign
           |> patch("/api/point-accounts/#{shop_id}", %{name: "Hacked"})
           |> json_response(404)

    assert foreign
           |> put("/api/point-account-defaults/#{point.id}", %{account_id: extra_id})
           |> json_response(404)

    assert foreign |> get("/api/point-accounts") |> json_response(200) == %{"data" => []}
  end
end
