defmodule RiceWeb.Api.SemiBridgeController do
  @moduledoc "Semi ↔ Rice 只读 S2S 桥（HMAC 鉴权）。"

  use RiceWeb, :controller

  alias Rice.SemiBridge

  plug :verify_hmac

  def wallet(conn, params) do
    case SemiBridge.wallet(params) do
      {:ok, data} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> json(%{data: data})

      {:error, :invalid_params} ->
        conn |> put_status(:unprocessable_entity) |> json(%{error: "invalid_params"})
    end
  end

  defp verify_hmac(conn, _opts) do
    ts = header_value(conn, "x-semi-timestamp")
    sig = header_value(conn, "x-semi-signature")
    raw_body = Map.get(conn.assigns, :raw_body, "")

    case SemiBridge.verify_signature(conn.method, conn.request_path, raw_body, ts, sig) do
      :ok ->
        conn

      {:error, :not_configured} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{error: "bridge_not_configured"})
        |> halt()

      {:error, :timestamp_expired} ->
        conn |> put_status(:unauthorized) |> json(%{error: "timestamp_expired"}) |> halt()

      {:error, :invalid_signature} ->
        conn |> put_status(:unauthorized) |> json(%{error: "invalid_signature"}) |> halt()
    end
  end

  defp header_value(conn, name) do
    case get_req_header(conn, name) do
      [value | _] -> value
      _ -> nil
    end
  end
end
