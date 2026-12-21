defmodule RiceWeb.Api.AppWalletController do
  use RiceWeb, :controller
  alias Rice.Points.{AppWallets, LegacyCutover}

  def index(conn, _), do: respond(conn, {:ok, AppWallets.list(conn.assigns.current_user.id)})

  def create(conn, params) do
    params =
      if params["point_id"] == "rice",
        do: Map.put(params, "point_id", LegacyCutover.point_id()),
        else: params

    respond(conn, AppWallets.register(conn.assigns.current_user.id, params))
  end

  for {handler, action} <- [rotate: :rotate, pause: :pause, owner_close: :close] do
    def unquote(handler)(conn, %{"wallet" => wallet}),
      do:
        respond(
          conn,
          AppWallets.manage(wallet, {:owner, conn.assigns.current_user.id}, unquote(action))
        )
  end

  def current(conn, _), do: authorized(conn, &AppWallets.current/1)

  def transfer(conn, %{"wallet" => wallet} = params),
    do: authorized(conn, &AppWallets.transfer(wallet, &1, params))

  def close(conn, %{"wallet" => wallet}),
    do: authorized(conn, &AppWallets.manage(wallet, {:key, &1}, :close))

  defp authorized(conn, fun) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> key] when byte_size(key) > 0 -> respond(conn, fun.(key))
      _ -> respond(conn, {:error, :invalid_credential})
    end
  end

  defp respond(conn, {:ok, data}),
    do: conn |> put_resp_header("cache-control", "no-store") |> json(%{data: data})

  defp respond(conn, {:error, reason}) do
    status =
      case reason do
        :invalid_credential ->
          401

        :not_found ->
          404

        r
        when r in [
               :already_registered,
               :budget_exhausted,
               :insufficient_balance,
               :inactive_wallet,
               :not_started,
               :expired,
               :idempotency_conflict
             ] ->
          409

        _ ->
          422
      end

    conn
    |> put_status(status)
    |> json(%{error: if(is_atom(reason), do: reason, else: :invalid_request)})
  end
end
