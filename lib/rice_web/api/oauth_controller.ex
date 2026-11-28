defmodule RiceWeb.Api.OAuthController do
  use RiceWeb, :controller
  alias Rice.OAuthProvider

  def prepare(conn, params), do: respond(conn, OAuthProvider.prepare(params))

  def consent(conn, params),
    do: respond(conn, OAuthProvider.consent(params["request"], conn.assigns.current_user))

  def decide(conn, params),
    do:
      respond(
        conn,
        OAuthProvider.decide(
          params["ticket"],
          conn.assigns.current_user,
          params["decision"],
          conn.body_params["pds_token"]
        )
      )

  def token(conn, _params), do: respond(conn, OAuthProvider.exchange(conn.body_params))

  def userinfo(conn, _) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> respond(conn, OAuthProvider.userinfo(token))
      _ -> respond(conn, {:error, :invalid_token})
    end
  end

  defp respond(conn, {:ok, data}),
    do: conn |> put_resp_header("cache-control", "no-store") |> json(data)

  defp respond(conn, {:error, error}) do
    conn
    |> put_status(if(error in [:invalid_client, :invalid_token], do: 401, else: 400))
    |> put_resp_header("cache-control", "no-store")
    |> json(%{error: error})
  end
end
