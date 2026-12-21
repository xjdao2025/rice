defmodule RiceWeb.Api.AppWalletControllerTest do
  use RiceWeb.ConnCase
  import Ecto.Query
  alias Rice.{Repo, Tsid}
  alias Rice.Points.{Balance, Point, WalletAccounts, Faucets, AppWallets}

  setup %{conn: conn} do
    {owner, token} = user_with_token()
    point = Repo.insert!(%Point{issuer_community_id: Tsid.generate(), code: "RICE"})
    {:ok, payer} = WalletAccounts.ensure_recipient(point.id, owner.id)
    Repo.update_all(from(b in Balance, where: b.account_id == ^payer.id), set: [available: 100])

    %{
      owner: owner.id,
      auth: put_req_header(conn, "authorization", "Bearer " <> token),
      user: user_fixture().id,
      payer: payer.id,
      params: %{"name" => "test", "point_id" => point.id, "budget" => 30}
    }
  end

  defp balance(id), do: Repo.get_by!(Balance, account_id: id).available

  test "different payouts, retry, exhaustion, refund and credential boundaries", c do
    %{"data" => %{"wallet_id" => wallet, "credential" => key, "id" => app}} =
      post(c.auth, "/api/app-wallets", c.params) |> json_response(200)

    assert balance(c.payer) == 70
    assert {:error, :invalid_credential} = Faucets.claim(app, key, c.user)
    client = put_req_header(c.conn, "authorization", "Bearer " <> key)
    path = "/v1/app-wallets/#{wallet}/transfers"
    body = %{recipient_id: c.user, amount: 7, idempotency_key: "day:1", memo: "check-in"}
    assert json_response(post(c.auth, path, body), 401)
    assert json_response(post(client, "/v1/app-wallets/#{Tsid.generate()}/transfers", body), 401)

    for bad <- [0, -1, 0.5, "7"] do
      assert json_response(post(client, path, %{body | amount: bad}), 422)
    end

    result = json_response(post(client, path, body), 200)
    assert result == json_response(post(client, path, body), 200)

    for conflict <- [
          %{body | amount: 9},
          %{body | recipient_id: c.owner},
          %{body | memo: "other"}
        ] do
      assert %{"error" => "idempotency_conflict"} =
               json_response(post(client, path, conflict), 409)
    end

    assert json_response(post(client, path, %{body | amount: 9, idempotency_key: "day:2"}), 200)

    assert %{"error" => "budget_exhausted"} =
             json_response(
               post(client, path, %{body | amount: 15, idempotency_key: "day:3"}),
               409
             )

    assert balance(wallet) == 14
    assert {:ok, recipient} = WalletAccounts.fetch(c.params["point_id"], c.user)
    assert balance(recipient.id) == 16

    assert %{"data" => %{"distributed" => 16}} =
             json_response(get(client, "/v1/app-wallets/current"), 200)

    for _ <- 1..2 do
      assert %{"data" => %{"refunded" => 14}} =
               json_response(post(client, "/v1/app-wallets/#{wallet}/close", %{}), 200)
    end

    assert balance(wallet) == 0 and balance(c.payer) == 84
    assert result == json_response(post(client, path, body), 200)

    assert %{"error" => "inactive_wallet"} =
             json_response(post(client, path, %{body | idempotency_key: "next"}), 409)
  end

  test "date restrictions, credential digest, rotation and owner recovery", c do
    now = System.system_time(:second)
    secret = Base.url_encode64(:crypto.strong_rand_bytes(32))

    params =
      Map.merge(c.params, %{
        "credential_digest" => Base.encode16(:crypto.hash(:sha256, secret)),
        "starts_at" => now + 100,
        "expires_at" => now + 200
      })

    assert {:ok, %{wallet_id: wallet, credential: nil}} = AppWallets.register(c.owner, params)
    assert {:error, :already_registered} = AppWallets.register(c.owner, params)
    body = %{"recipient_id" => c.user, "amount" => 1, "idempotency_key" => "award"}
    assert {:error, :not_started} = AppWallets.transfer(wallet, secret, body)
    assert {:error, :not_found} = AppWallets.manage(wallet, {:owner, c.user}, :close)

    Repo.update_all(from(a in "faucet_apps", where: a.wallet_id == ^wallet),
      set: [starts_at: now - 20, expires_at: now - 1]
    )

    assert {:error, :expired} = AppWallets.transfer(wallet, secret, body)
    assert {:ok, %{credential: rotated}} = AppWallets.manage(wallet, {:owner, c.owner}, :rotate)
    assert {:error, :invalid_credential} = AppWallets.current(secret)
    assert {:ok, _} = AppWallets.manage(wallet, {:owner, c.owner}, :pause)
    assert {:error, :inactive_wallet} = AppWallets.transfer(wallet, rotated, body)
    assert {:ok, %{refunded: 30}} = AppWallets.manage(wallet, {:owner, c.owner}, :close)
    assert balance(c.payer) == 100
  end

  test "a legacy key cannot spend freely and old receipts survive explicit migration", c do
    {:ok, f} = Faucets.register(c.owner, Map.put(c.params, "amount", 10))
    req = %{"recipient_id" => c.user, "amount" => 10, "idempotency_key" => "claim:" <> c.user}
    assert {:error, :invalid_credential} = AppWallets.transfer(f.wallet_id, f.credential, req)
    {:ok, old} = Faucets.claim(f.id, f.credential, c.user)

    Repo.update_all(from(a in "faucet_apps", where: a.id == ^f.id),
      set: [generic: true, digest: :crypto.hash(:sha256, "rotated")]
    )

    assert {:ok, receipt} = AppWallets.transfer(f.wallet_id, "rotated", req)
    assert receipt.transaction_id == old.transaction_id and balance(f.wallet_id) == 20
  end
end
