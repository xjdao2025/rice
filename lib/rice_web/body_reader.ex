defmodule RiceWeb.BodyReader do
  @moduledoc """
  Custom Plug.Parsers body reader that caches raw request bytes in
  `conn.assigns[:raw_body]` for `/api/semi` routes so HMAC-SHA256 signatures
  can be verified against the exact wire payload.
  """

  @spec read_body(Plug.Conn.t(), keyword()) ::
          {:ok, binary(), Plug.Conn.t()}
          | {:more, binary(), Plug.Conn.t()}
          | {:error, term()}
  def read_body(%Plug.Conn{request_path: "/api/semi" <> _} = conn, opts) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} ->
        raw = Map.get(conn.assigns, :raw_body, "") <> body
        {:ok, body, Plug.Conn.assign(conn, :raw_body, raw)}

      {:more, body, conn} ->
        raw = Map.get(conn.assigns, :raw_body, "") <> body
        {:more, body, Plug.Conn.assign(conn, :raw_body, raw)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def read_body(conn, opts), do: Plug.Conn.read_body(conn, opts)
end
