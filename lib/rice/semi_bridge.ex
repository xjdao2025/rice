defmodule Rice.SemiBridge do
  @moduledoc """
  Semi 服务端到服务端的只读桥。

  校验 HMAC-SHA256 签名，并按 `semi_links.semi_sub` 找回已绑定的 rice 用户。
  未绑定只返回 `linked: false`：不建号、不按联系方式自动认领、不写库。
  """

  alias Rice.Accounts
  alias Rice.Accounts.SemiLink
  alias Rice.Accounts.User

  @default_skew_seconds 300

  @doc "至少配置了一把桥密钥。"
  @spec configured?() :: boolean()
  def configured?, do: active_secrets() != []

  @doc "请求签名：timestamp\nMETHOD\npath\nsha256(raw_body) 的 HMAC-SHA256 小写 hex。"
  @spec sign(String.t(), String.t(), String.t(), binary(), integer() | String.t()) :: String.t()
  def sign(secret, method, path, raw_body, timestamp)
      when is_binary(secret) and is_binary(method) and is_binary(path) and is_binary(raw_body) do
    ts = to_string(timestamp)
    body_hash = :crypto.hash(:sha256, raw_body) |> Base.encode16(case: :lower)
    payload = "#{ts}\n#{String.upcase(method)}\n#{path}\n#{body_hash}"
    :crypto.mac(:hmac, :sha256, secret, payload) |> Base.encode16(case: :lower)
  end

  @spec verify_signature(
          String.t(),
          String.t(),
          binary(),
          String.t() | nil,
          String.t() | nil,
          integer()
        ) :: :ok | {:error, :not_configured | :invalid_signature | :timestamp_expired}
  def verify_signature(
        method,
        path,
        raw_body,
        timestamp_header,
        signature_header,
        now \\ System.system_time(:second)
      ) do
    secrets = active_secrets()

    cond do
      secrets == [] ->
        {:error, :not_configured}

      not is_binary(timestamp_header) or not is_binary(signature_header) ->
        {:error, :invalid_signature}

      true ->
        with {:ok, ts} <- parse_timestamp(timestamp_header),
             :ok <- check_skew(ts, now) do
          sig = String.downcase(String.trim(signature_header))

          valid? =
            Enum.any?(secrets, fn secret ->
              expected = sign(secret, method, path, raw_body, ts)
              byte_size(sig) == byte_size(expected) and Plug.Crypto.secure_compare(sig, expected)
            end)

          if valid?, do: :ok, else: {:error, :invalid_signature}
        end
    end
  end

  @doc "返回 Semi 用户在乡建的稻米余额摘要；未绑定返回 linked: false。"
  @spec wallet(map()) :: {:ok, map()} | {:error, :invalid_params}
  def wallet(%{"semi_sub" => sub}) when is_binary(sub) do
    sub = String.trim(sub)

    if sub == "" or byte_size(sub) > 128 do
      {:error, :invalid_params}
    else
      with %SemiLink{did: did} <- Accounts.get_link_by_sub(sub),
           %User{disabled_at: nil} = user <- Accounts.get_user_by_did(did) do
        {:ok, %{linked: true, balance: user.grain_balance, frozen: user.grain_frozen_balance}}
      else
        _ -> {:ok, %{linked: false}}
      end
    end
  end

  def wallet(_), do: {:error, :invalid_params}

  defp active_secrets do
    cfg = Application.get_env(:rice, :semi_bridge, [])

    [cfg[:secret], cfg[:previous_secret]]
    |> Enum.filter(&(is_binary(&1) and byte_size(&1) > 0))
  end

  defp max_skew_seconds do
    Application.get_env(:rice, :semi_bridge, [])
    |> Keyword.get(:max_skew_seconds, @default_skew_seconds)
  end

  defp parse_timestamp(raw) do
    case Integer.parse(String.trim(raw)) do
      {ts, ""} when ts > 0 -> {:ok, ts}
      _ -> {:error, :invalid_signature}
    end
  end

  defp check_skew(ts, now) do
    if abs(now - ts) <= max_skew_seconds(), do: :ok, else: {:error, :timestamp_expired}
  end
end
