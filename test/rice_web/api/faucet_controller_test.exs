defmodule RiceWeb.Api.FaucetControllerTest do
  use RiceWeb.ConnCase
  import Ecto.Query
  alias Rice.{Repo, Tsid}
  alias Rice.Points.{Balance, Point, WalletAccounts}

  test "owner registers and app key disburses only the configured amount", %{conn: conn} do
    {owner, token} = user_with_token()
    recipient = user_fixture()
    point = Repo.insert!(%Point{issuer_community_id: Tsid.generate(), code: "DEMO"})
    {:ok, payer} = WalletAccounts.ensure_recipient(point.id, owner.id)
    Repo.update_all(from(b in Balance, where: b.account_id == ^payer.id), set: [available: 1000])

    registration = %{
      "name" => "Point Demo Faucet",
      "point_id" => point.id,
      "budget" => 1000,
      "amount" => 10
    }

    owner_conn = put_req_header(conn, "authorization", "Bearer " <> token)

    %{"data" => %{"id" => id, "credential" => key}} =
      owner_conn |> post("/api/faucet-apps", registration) |> json_response(200)

    path = "/v1/faucet-apps/#{id}/claims"
    assert json_response(post(owner_conn, path, %{user_id: recipient.id}), 401)
    client = put_req_header(conn, "authorization", "Bearer " <> key)
    result = client |> post(path, %{user_id: recipient.id, amount: 1000}) |> json_response(200)
    assert %{"data" => %{"amount" => 10}} = result
    assert result == json_response(post(client, path, %{user_id: recipient.id}), 200)
    assert json_response(post(client, "/api/faucet-apps", registration), 401)
  end
end
