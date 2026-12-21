defmodule RiceWeb.Api.WalletController do
  use RiceWeb, :controller

  def show(conn, %{"view" => "summary"}) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> json(%{data: Rice.Grains.wallet_summary(conn.assigns.current_user)})
  end

  def show(conn, %{"view" => "balance"}) do
    {balance, frozen} = Rice.Grains.balances(conn.assigns.current_user)

    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> json(%{data: %{balance: balance, frozen: frozen}})
  end

  def show(conn, params),
    do: json(conn, %{data: Rice.Grains.wallet(conn.assigns.current_user, params)})
end
