defmodule RiceWeb.Api.OAuthPostController do
  use RiceWeb, :controller

  def create(conn, _) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         [key] <- get_req_header(conn, "idempotency-key"),
         {:ok, result} <- Rice.OAuthPosts.publish(token, key, conn.body_params) do
      conn |> put_status(201) |> json(result)
    else
      {:error, reason} ->
        error(conn, reason)

      _ ->
        error(
          conn,
          if(get_req_header(conn, "authorization") == [],
            do: :invalid_token,
            else: :invalid_request
          )
        )
    end
  end

  defp error(conn, reason) do
    status = %{
      invalid_token: 401,
      insufficient_scope: 403,
      idempotency_conflict: 409,
      invalid_content: 422,
      content_blocked: 422,
      too_many_requests: 429,
      publication_unavailable: 503,
      moderation_unavailable: 503
    }

    conn |> put_status(Map.get(status, reason, 400)) |> json(%{error: reason})
  end
end
