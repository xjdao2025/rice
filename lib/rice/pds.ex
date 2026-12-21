defmodule Rice.PDS do
  @moduledoc """
  Minimal AT Protocol PDS client. rice runs on the same host as the PDS and
  reaches it over the internal address (no Cloudflare hop). Only the two XRPC
  procedures the identity bridge needs are implemented.

  实现 `Rice.PDS.Api`;测试通过 `config :rice, :pds_client` 换成 Mox。
  """
  @behaviour Rice.PDS.Api

  defp email_login_config do
    secret =
      Application.get_env(:rice, :email_login_secret, System.get_env("RICE_EMAIL_LOGIN_SECRET"))

    url =
      Application.get_env(
        :rice,
        :email_login_url,
        System.get_env("RICE_EMAIL_LOGIN_PDS_URL") || base_url()
      )

    if is_binary(secret) and byte_size(secret) >= 64 and is_binary(url) and local_service?(url),
      do: {secret, url}
  end

  # Never send the short-lived assertion to a remote URL, even when a private
  # network address is configured. Some PDS instances bind only to the host LAN IP.
  defp local_service?(url) do
    with [_, host, port] <- Regex.run(~r|\Ahttp://([0-9.]+):([0-9]{1,5})\z|, url),
         true <- String.to_integer(port) in 1..65535,
         {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(host)) do
      case ip do
        {127, 0, 0, 1} ->
          true

        {10, _, _, _} ->
          case :inet.getif() do
            {:ok, interfaces} -> Enum.any?(interfaces, fn {addr, _, _} -> addr == ip end)
            _ -> false
          end

        _ ->
          false
      end
    else
      _ -> false
    end
  end

  @spec email_login_enabled?() :: boolean()
  def email_login_enabled? do
    mailer = Rice.Notifications.impl()

    email_login_config() != nil and mailer != Rice.Notifications.Log and
      (mailer != Rice.Notifications.Dispatcher or
         Rice.Notifications.Dispatcher.available?("email"))
  end

  @impl true
  @spec create_email_session(String.t()) :: {:ok, map()} | {:error, :login_unavailable}
  def create_email_session(did) do
    with {secret, url} <- email_login_config(),
         proof = Phoenix.Token.sign(secret, "rice-email-login-v1", did),
         {:ok, %{status: 200, body: %{"did" => ^did} = session}} <-
           Req.post(url <> "/internal/rice-email-session",
             auth: {:bearer, proof},
             headers: [{"x-forwarded-proto", "https"}],
             json: %{},
             redirect: false,
             retry: false,
             receive_timeout: 5000
           ) do
      {:ok, session}
    else
      _ -> {:error, :login_unavailable}
    end
  end

  @doc "com.atproto.server.createSession — {identifier, password} → session."
  @impl true
  def create_session(identifier, password) do
    post("com.atproto.server.createSession", %{
      "identifier" => identifier,
      "password" => password
    })
  end

  @doc "com.atproto.server.createAccount — {email, handle, password} → session."
  @impl true
  def create_account(%{email: email, handle: handle, password: password}) do
    post("com.atproto.server.createAccount", %{
      "email" => email,
      "handle" => handle,
      "password" => password
    })
  end

  @doc "com.atproto.repo.getRecord for the actor's profile. {:ok, record} | :missing | {:error, _}."
  @impl true
  def get_profile(access_jwt, did) do
    url =
      base_url() <>
        "/xrpc/com.atproto.repo.getRecord?" <>
        URI.encode_query(%{
          "repo" => did,
          "collection" => "app.bsky.actor.profile",
          "rkey" => "self"
        })

    case Req.get(url, auth: {:bearer, access_jwt}, receive_timeout: 20_000) do
      {:ok, %{status: 200, body: %{"value" => record}}} ->
        {:ok, record}

      {:ok, %{status: 400, body: %{"error" => "RecordNotFound"}}} ->
        :missing

      {:ok, %{status: status, body: body}} ->
        {:error, {:pds, "getRecord", status, xrpc_error(body)}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  @doc "com.atproto.repo.putRecord — write the actor's profile record."
  @impl true
  def put_profile(access_jwt, did, %{} = record) do
    url = base_url() <> "/xrpc/com.atproto.repo.putRecord"

    body = %{
      "repo" => did,
      "collection" => "app.bsky.actor.profile",
      "rkey" => "self",
      "record" => Map.put(record, "$type", "app.bsky.actor.profile")
    }

    case Req.post(url, json: body, auth: {:bearer, access_jwt}, receive_timeout: 20_000) do
      {:ok, %{status: 200, body: ok}} ->
        {:ok, ok}

      {:ok, %{status: status, body: body}} ->
        {:error, {:pds, "putRecord", status, xrpc_error(body)}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  @doc """
  com.atproto.admin.updateAccountPassword —— 重置密码。

  ⚠️ 这个接口要的是**完整的 HTTP Basic 头**(`Basic base64(admin:密码)`),
  不是裸密码。2026-07 生产上 `BlueSky__AdminToken` 配成了裸密码,
  reset-password 一直 500。
  """
  @impl true
  def update_account_password(did, password) do
    url = base_url() <> "/xrpc/com.atproto.admin.updateAccountPassword"

    case Req.post(url,
           json: %{"did" => did, "password" => password},
           headers: [{"authorization", admin_auth()}],
           receive_timeout: 20_000
         ) do
      {:ok, %{status: status}} when status in 200..299 ->
        :ok

      {:ok, %{status: status, body: body}} ->
        {:error, {:pds, "updateAccountPassword", status, xrpc_error(body)}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  defp admin_auth do
    case config()[:admin_password] do
      nil -> raise "PDS 管理凭据未配置(PDS_ADMIN_PASSWORD)"
      password -> "Basic " <> Base.encode64("admin:" <> password)
    end
  end

  # Both procedures return the same success shape: did/handle/accessJwt/refreshJwt.
  defp post(method, body) do
    url = base_url() <> "/xrpc/" <> method

    case Req.post(url, json: body, receive_timeout: 20_000) do
      {:ok, %{status: 200, body: %{"did" => _} = ok}} ->
        {:ok, ok}

      {:ok, %{status: status, body: body}} ->
        {:error, {:pds, method, status, xrpc_error(body)}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  # XRPC errors: %{"error" => "Name", "message" => "..."}
  defp xrpc_error(%{"error" => e, "message" => m}), do: "#{e}: #{m}"
  defp xrpc_error(%{"error" => e}), do: e
  defp xrpc_error(_), do: "unknown error"

  defp base_url, do: config()[:base_url]
  @impl true
  def handle_domain, do: config()[:handle_domain]

  @impl true
  def email_domain, do: config()[:email_domain]

  defp config, do: Application.fetch_env!(:rice, :pds)
end
