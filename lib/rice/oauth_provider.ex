defmodule Rice.OAuthProvider do
  @moduledoc "Confidential web clients using authorization code, PKCE S256 and UserInfo."
  import Ecto.Query
  alias Rice.{Accounts.User, Repo}

  @clients "oauth_clients"
  @grants "oauth_authorizations"
  @scopes ~w(identity profile)
  defp random, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
  defp hash(s), do: :crypto.hash(:sha256, s)
  defp now, do: System.system_time(:second)

  def register(name, redirect, scopes \\ @scopes, owner_id \\ nil) do
    if name != "" and valid_metadata?(redirect, scopes) do
      id = random()
      secret = random()

      Repo.insert_all(@clients, [
        %{
          id: id,
          owner_id: owner_id,
          secret_hash: hash(secret),
          name: name,
          redirect_uri: redirect,
          scopes: scopes
        }
      ])

      {:ok, %{client_id: id, client_secret: secret}}
    else
      {:error, :invalid_client_metadata}
    end
  end

  defp valid_metadata?(redirect, scopes) do
    uri = URI.parse(redirect)

    uri.scheme == "https" and is_binary(uri.host) and uri.host != "" and
      is_nil(uri.fragment) and is_nil(uri.userinfo) and is_nil(uri.query) and
      not String.match?(redirect, ~r/[[:space:]\\]/) and "identity" in scopes and
      scopes -- (@scopes ++ ["posts:write"]) == []
  end

  defp owned(owner), do: from(c in @clients, where: c.owner_id == ^owner)

  def list_owned(owner) do
    {:ok,
     %{
       apps:
         Repo.all(
           from(c in owned(owner),
             order_by: [c.name, c.id],
             select: map(c, [:id, :name, :active, :redirect_uri, :scopes])
           )
         )
     }}
  end

  def manage(owner, id, %{"action" => "update", "redirect_uri" => uri, "scopes" => scopes})
      when is_binary(uri) and byte_size(uri) <= 2048 and is_list(scopes) and length(scopes) <= 3 do
    if valid_metadata?(uri, scopes) do
      change_owned(owner, id, [redirect_uri: uri, scopes: scopes], %{})
    else
      {:error, :invalid_client_metadata}
    end
  end

  def manage(owner, id, %{"action" => "rotate"}) do
    secret = random()
    change_owned(owner, id, [secret_hash: hash(secret)], %{client_id: id, client_secret: secret})
  end

  def manage(owner, id, %{"action" => "disable"}),
    do: change_owned(owner, id, [active: false], %{})

  def manage(_, _, _), do: {:error, :invalid_client_metadata}

  defp change_owned(owner, id, changes, response) do
    case Repo.update_all(from(c in owned(owner), where: c.id == ^id and c.active), set: changes) do
      {1, _} -> {:ok, response}
      _ -> {:error, :unavailable_client}
    end
  end

  defp permits?(client, grant),
    do:
      client.redirect_uri == grant.redirect_uri and
        String.split(grant.scope) -- client.scopes == []

  def prune_expired do
    # Keep consumed request identifiers until the encrypted request itself has expired.
    Repo.delete_all(from(g in @grants, where: g.expires < ^(now() - 600)))
  end

  def rotate(id) do
    secret = random()

    case Repo.update_all(from(c in @clients, where: c.id == ^id),
           set: [secret_hash: hash(secret)]
         ) do
      {1, _} -> {:ok, secret}
      _ -> {:error, :unknown_client}
    end
  end

  def disable(id),
    do: Repo.update_all(from(c in @clients, where: c.id == ^id), set: [active: false])

  defp client(id),
    do:
      from(c in @clients,
        where: c.id == ^id and c.active,
        select: map(c, [:id, :name, :redirect_uri, :secret_hash, :scopes])
      )

  defp valid?(s, max), do: is_binary(s) and byte_size(s) in 1..max

  def prepare(%{
        "client_id" => id,
        "response_type" => "code",
        "redirect_uri" => redirect,
        "state" => state,
        "scope" => scope,
        "code_challenge_method" => "S256",
        "code_challenge" => challenge
      }) do
    with true <-
           valid?(id, 128) and valid?(state, 512) and valid?(scope, 100) and valid?(challenge, 43),
         true <- Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, challenge),
         %{redirect_uri: ^redirect} = c <- Repo.one(client(id)),
         scopes = String.split(scope, " ", trim: true),
         true <- "identity" in scopes and scopes -- c.scopes == [] do
      payload = %{
        client_id: id,
        state: state,
        redirect_uri: redirect,
        scope: Enum.join(scopes, " "),
        challenge: challenge
      }

      {:ok, %{request: Phoenix.Token.encrypt(RiceWeb.Endpoint, "oauth-request-v1", payload)}}
    else
      _ -> {:error, :invalid_request}
    end
  end

  def prepare(_), do: {:error, :invalid_request}

  def consent(request, user) do
    with true <- valid?(request, 8192),
         {:ok, payload} <-
           Phoenix.Token.decrypt(RiceWeb.Endpoint, "oauth-request-v1", request, max_age: 600),
         %{name: name} = c <- Repo.one(client(payload.client_id)),
         true <- permits?(c, payload) do
      ticket = request

      Repo.insert_all(
        @grants,
        [
          Map.merge(payload, %{
            id: hash(ticket),
            request_hash: hash(request),
            user_id: user.id,
            stage: "consent",
            expires: now() + 300
          })
        ],
        on_conflict: :nothing
      )

      if Repo.exists?(from(g in grant(ticket, "consent"), where: g.user_id == ^user.id)) do
        {:ok,
         %{
           ticket: ticket,
           client_name: name,
           scope: payload.scope,
           handle: user.handle,
           redirect_uri: payload.redirect_uri
         }}
      else
        {:error, :invalid_request}
      end
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp grant(id, stage) do
    from(g in @grants,
      where: g.id == ^hash(id) and g.stage == ^stage and g.expires > ^now(),
      select: map(g, [:id, :client_id, :user_id, :state, :redirect_uri, :scope, :challenge])
    )
  end

  def decide(ticket, user, decision, writer \\ nil)

  def decide(ticket, user, decision, writer)
      when is_binary(ticket) and decision in ["approve", "deny"] do
    Repo.transaction(fn ->
      g =
        Repo.one(
          from(g in grant(ticket, "consent"), where: g.user_id == ^user.id, lock: "FOR UPDATE")
        ) || Repo.rollback(:invalid_request)

      c = Repo.one(client(g.client_id)) || Repo.rollback(:invalid_request)
      permits?(c, g) || Repo.rollback(:invalid_request)

      query =
        if decision == "approve" do
          if "posts:write" in String.split(g.scope) do
            case Rice.OAuthPosts.verify_writer(writer, user.did) do
              :ok ->
                Repo.update_all(from(x in @grants, where: x.id == ^g.id),
                  set: [writer_cipher: Rice.Vault.encrypt(writer)]
                )

              {:error, reason} ->
                Repo.rollback(reason)
            end
          end

          code = advance(g, "code", 60)
          %{code: code, state: g.state}
        else
          advance(g, "denied", 600)
          %{error: "access_denied", state: g.state}
        end

      %{redirect_uri: g.redirect_uri <> "?" <> URI.encode_query(query)}
    end)
  end

  def decide(_, _, _, _), do: {:error, :invalid_request}

  defp advance(g, stage, seconds) do
    raw = random()

    Repo.update_all(from(x in @grants, where: x.id == ^g.id),
      set: [id: hash(raw), stage: stage, expires: now() + seconds]
    )

    raw
  end

  def exchange(%{
        "grant_type" => "authorization_code",
        "client_id" => id,
        "client_secret" => secret,
        "code" => code,
        "code_verifier" => verifier,
        "redirect_uri" => redirect
      }) do
    Repo.transaction(fn ->
      with true <- valid?(id, 128) and valid?(secret, 256),
           %{secret_hash: expected} = c <- Repo.one(from(c in client(id), lock: "FOR SHARE")),
           true <- Plug.Crypto.secure_compare(expected, hash(secret)) do
        with true <-
               valid?(code, 128) and valid?(verifier, 128) and
                 Regex.match?(~r/\A[A-Za-z0-9._~-]{43,128}\z/, verifier),
             %{client_id: ^id, redirect_uri: ^redirect} = g <-
               Repo.one(from(g in grant(code, "code"), lock: "FOR UPDATE")),
             true <- permits?(c, g),
             true <-
               Plug.Crypto.secure_compare(
                 g.challenge,
                 Base.url_encode64(hash(verifier), padding: false)
               ) do
          %{
            access_token: advance(g, "token", 900),
            token_type: "Bearer",
            expires_in: 900,
            scope: g.scope
          }
        else
          _ -> Repo.rollback(:invalid_grant)
        end
      else
        _ -> Repo.rollback(:invalid_client)
      end
    end)
  end

  def exchange(_), do: {:error, :invalid_request}

  def writer(token) do
    row =
      Repo.one(
        from(g in exclude(grant(token, "token"), :select),
          join: c in @clients,
          on:
            c.id == g.client_id and c.active and
              fragment("string_to_array(?, ' ') <@ ?", g.scope, c.scopes),
          join: u in User,
          on: u.id == g.user_id and is_nil(u.disabled_at) and is_nil(u.deleted_at),
          select: %{
            did: u.did,
            user_id: u.id,
            client_id: c.id,
            scope: g.scope,
            cipher: g.writer_cipher
          }
        )
      )

    cond do
      is_nil(row) ->
        {:error, :invalid_token}

      "posts:write" not in String.split(row.scope) ->
        {:error, :insufficient_scope}

      true ->
        case Rice.Vault.decrypt(row.cipher) do
          {:ok, jwt} -> {:ok, Map.put(row, :jwt, jwt)}
          _ -> {:error, :invalid_token}
        end
    end
  end

  def userinfo(token) when is_binary(token) do
    result =
      Repo.one(
        from(g in exclude(grant(token, "token"), :select),
          join: c in @clients,
          on:
            c.id == g.client_id and c.active and
              fragment("string_to_array(?, ' ') <@ ?", g.scope, c.scopes),
          join: u in User,
          on: u.id == g.user_id and is_nil(u.deleted_at) and is_nil(u.disabled_at),
          select: %{sub: u.id, handle: u.handle, scope: g.scope}
        )
      )

    case result do
      nil ->
        {:error, :invalid_token}

      user ->
        {:ok,
         Map.take(
           user,
           if("profile" in String.split(user.scope), do: [:sub, :handle], else: [:sub])
         )}
    end
  end
end
