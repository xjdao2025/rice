defmodule RiceWeb.Api.OAuthController do
  use RiceWeb, :controller
  alias Rice.OAuthProvider

  def register(conn, %{"name" => name, "redirect_uri" => uri, "scopes" => scopes})
      when is_binary(name) and byte_size(name) <= 160 and is_binary(uri) and
             byte_size(uri) <= 2048 and is_list(scopes) and length(scopes) <= 3 do
    respond(
      conn,
      OAuthProvider.register(String.trim(name), uri, scopes, conn.assigns.current_user.id)
    )
  end

  def register(conn, _), do: respond(conn, {:error, :invalid_client_metadata})

  def index(conn, _), do: respond(conn, OAuthProvider.list_owned(conn.assigns.current_user.id))

  def manage(conn, %{"id" => id}),
    do: respond(conn, OAuthProvider.manage(conn.assigns.current_user.id, id, conn.body_params))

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
