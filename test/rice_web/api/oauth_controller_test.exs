defmodule RiceWeb.Api.OAuthControllerTest do
  use RiceWeb.ConnCase, async: true
  alias Rice.OAuthProvider, as: Provider

  setup do
    redirect = "https://merchant.example/callback"
    {:ok, c} = Provider.register("Merchant", redirect)
    verifier = String.duplicate("x", 64)

    params = %{
      "client_id" => c.client_id,
      "redirect_uri" => redirect,
      "response_type" => "code",
      "state" => "test-state",
      "scope" => "identity profile",
      "code_challenge_method" => "S256",
      "code_challenge" => Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    }

    {user, session} = user_with_token()

    %{
      c: c,
      params: params,
      verifier: verifier,
      user: user,
      auth: put_req_header(build_conn(), "authorization", "Bearer " <> session)
    }
  end

  test "only the registering owner can list, edit, rotate or disable a client", ctx do
    {:ok, c} =
      Provider.register("Owner app", ctx.params["redirect_uri"], ["identity"], ctx.user.id)

    other = user_fixture()
    assert {:ok, %{apps: []}} = Provider.list_owned(other.id)
    assert {:ok, %{apps: [app]}} = Provider.list_owned(ctx.user.id)
    refute Map.has_key?(app, :secret_hash)

    edit = %{
      "action" => "update",
      "redirect_uri" => "https://merchant.example/new",
      "scopes" => ["identity", "profile"]
    }

    for action <- [edit, %{"action" => "rotate"}, %{"action" => "disable"}] do
      assert {:error, :unavailable_client} = Provider.manage(other.id, c.client_id, action)
    end

    assert {:ok, %{}} = Provider.manage(ctx.user.id, c.client_id, edit)

    assert {:ok, %{client_secret: secret}} =
             Provider.manage(ctx.user.id, c.client_id, %{"action" => "rotate"})

    refute secret == c.client_secret
    assert {:ok, %{}} = Provider.manage(ctx.user.id, c.client_id, %{"action" => "disable"})
    assert {:error, :unavailable_client} = Provider.manage(ctx.user.id, c.client_id, edit)
  end

  test "self registration requires login and binds credentials to the owner", ctx do
    params = %{
      name: "Reader",
      redirect_uri: "https://reader.example/callback",
      scopes: ["identity"]
    }

    build_conn() |> post("/api/oauth/clients", params) |> json_response(401)
    ctx.auth |> post("/api/oauth/clients", %{params | scopes: ["admin"]}) |> json_response(400)

    %{"client_id" => id, "client_secret" => secret} =
      ctx.auth |> post("/api/oauth/clients", params) |> json_response(200)

    %{rows: [[owner, hash]]} =
      Rice.Repo.query!("SELECT owner_id, secret_hash FROM oauth_clients WHERE id = $1", [id])

    assert owner == ctx.user.id
    assert hash == :crypto.hash(:sha256, secret)
  end

  test "authenticated consent, exchange, scoped userinfo and credential separation", ctx do
    p = ctx.params
    %{"request" => request} = build_conn() |> post("/api/oauth/requests", p) |> json_response(200)

    %{"ticket" => ticket} =
      ctx.auth |> post("/api/oauth/consent", %{request: request}) |> json_response(200)

    assert {:error, :invalid_request} = Provider.consent(request, user_fixture())

    %{"redirect_uri" => url} =
      ctx.auth
      |> post("/api/oauth/decision", %{ticket: ticket, decision: "approve"})
      |> json_response(200)

    assert %{"code" => code, "state" => "test-state"} = URI.decode_query(URI.parse(url).query)
    assert {:error, :invalid_request} = Provider.consent(request, ctx.user)
    assert {:error, :invalid_request} = Provider.decide(ticket, ctx.user, "approve")

    body = %{
      "grant_type" => "authorization_code",
      "code" => code,
      "client_id" => ctx.c.client_id,
      "client_secret" => ctx.c.client_secret,
      "redirect_uri" => p["redirect_uri"],
      "code_verifier" => ctx.verifier
    }

    assert {:error, :invalid_grant} =
             Provider.exchange(%{body | "code_verifier" => String.duplicate("a", 50)})

    assert {:error, :invalid_client} = Provider.exchange(%{body | "client_secret" => "wrong"})

    %{"access_token" => token} =
      build_conn() |> post("/api/oauth/token", body) |> json_response(200)

    assert {:error, :invalid_grant} = Provider.exchange(body)
    conn = put_req_header(build_conn(), "authorization", "Bearer " <> token)

    assert conn |> get("/api/oauth/userinfo") |> json_response(200) == %{
             "sub" => ctx.user.id,
             "handle" => ctx.user.handle
           }

    assert conn |> get("/api/users/me") |> json_response(401)
    Provider.disable(ctx.c.client_id)
    assert {:error, :invalid_token} = Provider.userinfo(token)
  end

  test "invalid redirects and scopes fail locally; denial preserves state", ctx do
    assert {:error, :invalid_request} =
             Provider.prepare(%{ctx.params | "redirect_uri" => "https://other.example/"})

    assert {:error, :invalid_request} =
             Provider.prepare(%{ctx.params | "scope" => "identity payments"})

    {:ok, %{request: request}} = Provider.prepare(ctx.params)
    {:ok, %{ticket: ticket}} = Provider.consent(request, ctx.user)
    {:ok, %{redirect_uri: url}} = Provider.decide(ticket, ctx.user, "deny")

    assert URI.decode_query(URI.parse(url).query) == %{
             "error" => "access_denied",
             "state" => "test-state"
           }

    assert {:error, :invalid_request} = Provider.consent(request, ctx.user)
  end

  defp code_request(ctx) do
    {:ok, %{request: request}} = Provider.prepare(%{ctx.params | "scope" => "identity"})
    {:ok, %{ticket: ticket}} = Provider.consent(request, ctx.user)
    {:ok, %{redirect_uri: url}} = Provider.decide(ticket, ctx.user, "approve")

    %{
      "grant_type" => "authorization_code",
      "code" => URI.decode_query(URI.parse(url).query)["code"],
      "client_id" => ctx.c.client_id,
      "client_secret" => ctx.c.client_secret,
      "redirect_uri" => ctx.params["redirect_uri"],
      "code_verifier" => ctx.verifier
    }
  end

  test "key rotation, expiry and identity-only disclosure", ctx do
    import Ecto.Query
    body = code_request(ctx)
    {:ok, secret} = Provider.rotate(ctx.c.client_id)
    assert {:error, :invalid_client} = Provider.exchange(body)
    updated = %{body | "client_secret" => secret}

    assert {:error, :invalid_grant} =
             Provider.exchange(%{
               updated
               | "redirect_uri" => "https://elsewhere.example/callback"
             })

    {:ok, %{access_token: token}} = Provider.exchange(updated)
    assert Provider.userinfo(token) == {:ok, %{sub: ctx.user.id}}

    another = code_request(ctx)

    Rice.Repo.update_all(
      from(g in "oauth_authorizations", where: g.client_id == ^ctx.c.client_id),
      set: [expires: 0]
    )

    assert {:error, :invalid_token} = Provider.userinfo(token)
    assert {:error, :invalid_grant} = Provider.exchange(%{another | "client_secret" => secret})
  end

  test "two competing exchanges produce one token", ctx do
    body = code_request(ctx)
    results = 1..2 |> Task.async_stream(fn _ -> Provider.exchange(body) end) |> Enum.to_list()
    assert Enum.count(results, &match?({:ok, {:ok, %{access_token: _}}}, &1)) == 1
    assert Enum.count(results, &match?({:ok, {:error, :invalid_grant}}, &1)) == 1
  end
end
