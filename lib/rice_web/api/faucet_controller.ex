defmodule RiceWeb.Api.FaucetController do
  use RiceWeb, :controller
  alias Rice.Points.Faucets

  def index(conn, _), do: respond(conn, {:ok, Faucets.apps(conn.assigns.current_user.id)})

  def create(conn, params),
    do: respond(conn, Faucets.register(conn.assigns.current_user.id, params))

  def rotate(conn, %{"id" => id}),
    do: respond(conn, Faucets.manage(conn.assigns.current_user.id, id, :rotate))

  def pause(conn, %{"id" => id}),
    do: respond(conn, Faucets.manage(conn.assigns.current_user.id, id, :pause))

  def claim(conn, %{"id" => id, "user_id" => user}) when is_binary(user) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> key] -> respond(conn, Faucets.claim(id, key, user))
      _ -> respond(conn, {:error, :invalid_credential})
    end
  end

  def claim(conn, _), do: respond(conn, {:error, :invalid_request})

  defp respond(conn, {:ok, data}),
    do: conn |> put_resp_header("cache-control", "no-store") |> json(%{data: data})

  defp respond(conn, {:error, reason}) do
    status =
      case reason do
        :invalid_credential ->
          401

        :not_found ->
          404

        reason when reason in [:already_registered, :budget_exhausted, :insufficient_balance] ->
          409

        _ ->
          422
      end

    conn
    |> put_status(status)
    |> json(%{error: if(is_atom(reason), do: reason, else: :invalid_request)})
  end
end
