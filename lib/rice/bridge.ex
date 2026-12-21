defmodule Rice.Bridge do
  @moduledoc """
  Turns a Semi identity into an AT Protocol PDS session.

  Existing subjects keep their DID. First-time matches use the signed local
  PDS session exchange without changing the account password. Conflicts
  must never fall through to provisioning.

  Returns `{:ok, %{did, handle, access_jwt, refresh_jwt}}` or `{:error, reason}`.
  """
  alias Rice.{Accounts, Repo, Vault}
  import Ecto.Query
  require Logger

  # 和 Rice.Accounts 一样走可替换实现 —— 测试里换成 Mox,不依赖跑着的 PDS。
  defp pds, do: Rice.PDS.Api.impl()

  @spec session_for(map()) ::
          {:ok,
           %{
             did: String.t(),
             handle: String.t(),
             access_jwt: String.t(),
             refresh_jwt: String.t(),
             rice_token: String.t() | nil
           }}
          | {:error, {:login | :provision | :adopt, term()}}
  def session_for(%{"sub" => sub} = userinfo) when is_binary(sub) and byte_size(sub) > 0 do
    result =
      case Accounts.get_link_by_sub(sub) do
        nil -> first_login(sub, userinfo)
        link -> login_existing(link, userinfo)
      end

    with {:ok, identity} <- result do
      ensure_profile(identity, userinfo)

      {:ok,
       identity
       |> Map.put(:rice_token, rice_token(identity, userinfo))}
    end
  end

  def session_for(_), do: {:error, {:login, :invalid_subject}}

  defp first_login(sub, info) do
    email = verified_email(info)
    phone = verified_phone(info)

    Repo.transaction(fn ->
      # Lock before checking for an absent row, including concurrent callbacks
      # for two different subjects claiming the same contact.
      for {kind, value} <- [{"sub", sub}, {"phone", phone}, {"email", email}], is_binary(value) do
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
          "semi:" <> kind <> ":" <> value
        ])
      end

      result =
        case Accounts.get_link_by_sub(sub) do
          nil -> match_or_create(sub, info, email, phone)
          link -> login_existing(link, info)
        end

      case result do
        {:ok, identity} -> identity
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # rice 档案 + rice API 令牌。**C 端的每个业务接口都要它** —— 提案、评论、
  # 稻米余额、改绑手机全走 `/api/*`,而那一层认的是 rice 自己的 Bearer 令牌,
  # 不是 PDS 的 accessJwt。桥接早期后端还是 core,只发 daoJwt 就够;C 端搬到
  # rice 之后不补这一步,Semi 用户能登录但一进任何页面都是 401。
  #
  # best-effort:建档或签令牌失败不该让登录失败 —— 用户至少还能用 AT Protocol
  # 那一半(时间线、发帖)。失败会记日志。
  defp rice_token(identity, userinfo) do
    attrs = Map.put(identity, :nickname, display_name(userinfo, identity.handle))

    with {:ok, user} <- Accounts.ensure_user_for_did(attrs),
         {:ok, token} <- Accounts.issue_token(user) do
      token
    else
      {:error, reason} ->
        Logger.warning("bridge: rice token failed for #{identity.did}: #{inspect(reason)}")
        nil
    end
  end

  # Write an initial app.bsky.actor.profile if the account has none — covers
  # both freshly provisioned accounts and older ones created before profile
  # bootstrap existed. Never overwrites an existing profile (the user may have
  # edited it in the app), and never fails the login: profile is cosmetic.
  defp ensure_profile(identity, userinfo) do
    case pds().get_profile(identity.access_jwt, identity.did) do
      :missing ->
        display_name = display_name(userinfo, identity.handle)

        case pds().put_profile(identity.access_jwt, identity.did, %{"displayName" => display_name}) do
          {:ok, _} ->
            :ok

          {:error, reason} ->
            Logger.warning(
              "bridge: profile bootstrap failed for #{identity.did}: #{inspect(reason)}"
            )
        end

      {:ok, _record} ->
        :ok

      {:error, reason} ->
        Logger.warning("bridge: profile check failed for #{identity.did}: #{inspect(reason)}")
    end
  end

  # Semi userinfo has no nickname/avatar; the best initial display name is the
  # Semi handle, falling back to the first label of the PDS handle.
  defp display_name(userinfo, pds_handle) do
    case String.trim(userinfo["handle"] || "") do
      "" -> pds_handle |> String.split(".") |> hd()
      s -> String.slice(s, 0, 64)
    end
  end

  # 已验证的邮箱或手机号对上唯一一个还没绑 Semi 的账号,就认领它,不再另开 PDS。
  # 未验证的联系方式不能用:否则别人在 Semi 填一个别人的邮箱就能拿走账号。
  # PDS 自己的 `*@<email_domain>` 邮箱也不是用户的联系方式。
  defp match_or_create(_, _, _, :invalid), do: {:error, {:adopt, :invalid_phone}}

  defp match_or_create(sub, info, email, phone) do
    users =
      [Accounts.get_user_by_phone(phone, "86"), Accounts.get_user_by_email(email)]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.id)

    case users do
      [] ->
        provision(sub, info, phone)

      [%Accounts.User{disabled_at: nil, did: did} = user] when is_binary(did) and did != "" ->
        Accounts.lock_pds_identity(did)

        with :ok <- Accounts.require_active_user(user.id),
             %Accounts.User{did: ^did} = current <-
               Repo.one(from u in Accounts.User, where: u.id == ^user.id, lock: "FOR UPDATE"),
             true <- same_contact?(current, phone, email),
             nil <- Accounts.get_link_by_did(did) do
          adopt_locked(sub, current, info)
        else
          _ -> {:error, {:adopt, :conflict}}
        end

      _ ->
        {:error, {:adopt, :conflict}}
    end
  end

  defp same_contact?(user, phone, email) do
    if phone && user.phone do
      user.phone_region == "86" and user.phone == phone
    else
      is_binary(email) and String.downcase(user.email || "") == email
    end
  end

  defp verified_email(%{"email" => email, "email_verified" => true}) when is_binary(email) do
    email = email |> String.trim() |> String.downcase()

    cond do
      email == "" ->
        nil

      String.ends_with?(email, [
        "@" <> String.downcase(pds().email_domain()),
        "@web5.xjdao.net",
        "@web5.xjdao.xyz"
      ]) ->
        nil

      true ->
        email
    end
  end

  defp verified_email(_), do: nil

  defp verified_phone(info) do
    case info do
      %{"phone_verified" => true, "phone" => phone} -> normalize_phone(phone)
      %{"phone_number_verified" => true, "phone_number" => phone} -> normalize_phone(phone)
      %{"phone_verified" => true, "mobile" => phone} -> normalize_phone(phone)
      _ -> nil
    end
  end

  defp normalize_phone(raw) when is_binary(raw) do
    case Regex.run(~r/\A(?:\+?86|0086)?(1[3-9][0-9]{9})\z/, String.replace(raw, ~r/[ ()-]/, "")) do
      [_, phone] -> phone
      _ -> :invalid
    end
  end

  defp normalize_phone(_), do: :invalid

  defp adopt_locked(sub, user, userinfo) do
    with {:ok, session} <- local_session(user.did),
         {:ok, _} <-
           Accounts.create_link(%{
             semi_sub: sub,
             did: user.did,
             handle: user.handle,
             account_password_ciphertext: Accounts.SemiLink.local_session_marker(),
             wallet_address: userinfo["wallet_address"]
           }) do
      {:ok, identity(session)}
    else
      {:error, reason} -> {:error, {:adopt, reason}}
    end
  end

  defp local_session(did) do
    case pds().create_email_session(did) do
      {:ok, %{"did" => ^did, "handle" => h, "accessJwt" => a, "refreshJwt" => r} = session}
      when is_binary(h) and h != "" and is_binary(a) and a != "" and is_binary(r) and r != "" ->
        {:ok, session}

      _ ->
        {:error, :session_unavailable}
    end
  end

  defp linked_session(link) do
    if link.account_password_ciphertext == Accounts.SemiLink.local_session_marker() do
      with %Accounts.User{} = user <- Accounts.get_user_by_did(link.did),
           :ok <- Accounts.require_active_user(user.id) do
        local_session(link.did)
      else
        _ -> {:error, :forbidden}
      end
    else
      with {:ok, password} <- Vault.decrypt(link.account_password_ciphertext) do
        pds().create_session(link.did, password)
      end
    end
  end

  @doc "Restore a mirrored binding after fresh Semi authentication and explicit user confirmation."
  @spec recover_test_link(String.t(), String.t(), String.t()) ::
          {:ok, :restored} | {:error, term()}
  def recover_test_link(sub, did, password)
      when is_binary(password) and byte_size(password) in 8..128 do
    if test_recovery_enabled?() do
      Rice.Repo.transaction(fn ->
        Accounts.lock_pds_identity(did)

        with %{did: ^did} = link <- Accounts.get_link_by_sub(sub),
             %Accounts.User{} = user <- Accounts.get_user_by_did(did),
             :ok <- Accounts.require_active_user(user.id),
             {:error, :decrypt_failed} <- Vault.decrypt(link.account_password_ciphertext) do
          # Commit the encrypted replacement only if the test PDS accepted the change.
          link
          |> Ecto.Changeset.change(account_password_ciphertext: Vault.encrypt(password))
          |> Rice.Repo.update!()

          {:ok, _} = Accounts.revoke_all_tokens(user)

          case pds().update_account_password(did, password) do
            :ok -> :restored
            {:error, _} -> Rice.Repo.rollback(:pds_reset_failed)
          end
        else
          _ -> Rice.Repo.rollback(:binding_changed)
        end
      end)
    else
      {:error, :unavailable}
    end
  end

  def recover_test_link(_, _, _), do: {:error, :weak_password}

  @spec test_recovery_enabled?() :: boolean()
  def test_recovery_enabled? do
    cfg = Application.fetch_env!(:rice, :pds)

    cfg[:base_url] == "https://web5.xjdao.net" and cfg[:public_url] == cfg[:base_url] and
      Application.fetch_env!(:rice, :semi)[:redirect_uri] == "https://xjdao.net/callback"
  end

  defp login_existing(link, userinfo) do
    {:ok, result} =
      Rice.Repo.transaction(fn ->
        Accounts.lock_pds_identity(link.did)
        # A reset may have completed while this request waited for the lock.
        sub = link.semi_sub

        with %{semi_sub: ^sub} = link <- Accounts.get_link_by_did(link.did),
             {:ok, session} <- linked_session(link),
             true <- session["did"] == link.did do
          Accounts.update_link_wallet(link, userinfo["wallet_address"])
          {:ok, identity(session)}
        else
          false -> {:error, {:login, :identity_mismatch}}
          {:error, reason} -> {:error, {:login, reason}}
          _ -> {:error, {:login, :binding_changed}}
        end
      end)

    result
  end

  defp provision(sub, userinfo, phone) do
    password = gen_password()
    base = handle_base(userinfo, sub)

    with {:ok, session} <- create_account(base, sub, password),
         attrs = %{
           semi_sub: sub,
           did: session["did"],
           handle: session["handle"],
           account_password_ciphertext: Vault.encrypt(password),
           wallet_address: userinfo["wallet_address"]
         },
         {:ok, _link} <- Accounts.create_link(attrs),
         {:ok, _} <-
           Accounts.ensure_user_for_did(%{
             did: attrs.did,
             handle: attrs.handle,
             phone: phone,
             nickname: display_name(userinfo, attrs.handle)
           }) do
      {:ok, identity(session)}
    else
      {:error, reason} -> {:error, {:provision, reason}}
    end
  end

  # Try `<base>.<domain>`; if the handle is taken, retry once with a short
  # sub-derived suffix (deterministic, effectively unique).
  defp create_account(base, sub, password) do
    domain = pds().handle_domain()

    case pds().create_account(%{
           email: email(base),
           handle: base <> "." <> domain,
           password: password
         }) do
      {:ok, session} ->
        {:ok, session}

      {:error, {:pds, _method, _status, _msg}} ->
        base2 = base <> "-" <> String.slice(sanitize(sub), 0, 6)

        pds().create_account(%{
          email: email(base2),
          handle: base2 <> "." <> domain,
          password: password
        })

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp handle_base(userinfo, sub) do
    case sanitize(userinfo["handle"] || "") do
      "" -> "u" <> String.slice(sanitize(sub), 0, 8)
      s -> String.slice(s, 0, 30)
    end
  end

  # AT Protocol handle labels: lowercase [a-z0-9-], no leading/trailing hyphen.
  defp sanitize(s) do
    s
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end

  defp email(local), do: local <> "@" <> pds().email_domain()

  defp gen_password, do: :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)

  defp identity(session) do
    %{
      did: session["did"],
      handle: session["handle"],
      access_jwt: session["accessJwt"],
      refresh_jwt: session["refreshJwt"]
    }
  end
end
