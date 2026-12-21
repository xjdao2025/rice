defmodule RiceWeb.Api.OAuthPostControllerTest do
  use RiceWeb.ConnCase, async: false
  alias Rice.OAuthProvider, as: Provider
  import Ecto.Query

  setup do
    opts = Req.default_options()
    Req.default_options(Keyword.put(opts, :plug, {Req.Test, __MODULE__}))
    on_exit(fn -> Req.default_options(opts) end)
    {user, token} = user_with_token()

    {:ok, client} =
      Provider.register(
        "Publishing client",
        "https://merchant.example/callback",
        ~w(identity posts:write)
      )

    verifier = String.duplicate("v", 64)

    params = %{
      "response_type" => "code",
      "client_id" => client.client_id,
      "redirect_uri" => "https://merchant.example/callback",
      "state" => "test",
      "scope" => "identity posts:write",
      "code_challenge_method" => "S256",
      "code_challenge" => Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    }

    %{user: user, token: token, client: client, params: params, verifier: verifier}
  end

  defp exchange(ctx, scope) do
    {:ok, %{request: request}} = Provider.prepare(%{ctx.params | "scope" => scope})
    {:ok, %{ticket: ticket}} = Provider.consent(request, ctx.user)
    {:ok, %{redirect_uri: url}} = Provider.decide(ticket, ctx.user, "approve", "pds-access")

    {:ok, %{access_token: access}} =
      Provider.exchange(%{
        "grant_type" => "authorization_code",
        "client_id" => ctx.client.client_id,
        "client_secret" => ctx.client.client_secret,
        "code_verifier" => ctx.verifier,
        "redirect_uri" => ctx.params["redirect_uri"],
        "code" => URI.decode_query(URI.parse(url).query)["code"]
      })

    build_conn()
    |> put_req_header("authorization", "Bearer " <> access)
    |> put_req_header("idempotency-key", "article-1")
  end

  test "scope and author consent are independently checked", ctx do
    reader = exchange(ctx, "identity")

    assert %{"error" => "insufficient_scope"} =
             reader |> post("/v1/posts", %{text: "hello"}) |> json_response(403)

    Req.Test.stub(__MODULE__, fn conn -> Req.Test.json(conn, %{did: "did:example:another"}) end)
    {:ok, %{request: req}} = Provider.prepare(ctx.params)
    {:ok, %{ticket: ticket}} = Provider.consent(req, ctx.user)

    assert {:error, :invalid_pds_session} =
             Provider.decide(ticket, ctx.user, "approve", "wrong-user-token")
  end

  test "article-only, retries including lost receipt, conflict and invalid content", ctx do
    {:ok, pds} = Agent.start_link(fn -> %{} end)

    Req.Test.stub(__MODULE__, fn conn ->
      case conn.request_path do
        "/xrpc/com.atproto.server.getSession" ->
          Req.Test.json(conn, %{did: ctx.user.did})

        "/xrpc/com.atproto.repo.createRecord" ->
          {:ok, raw, conn} = Plug.Conn.read_body(conn)
          p = Jason.decode!(raw)
          uri = "at://" <> p["repo"] <> "/" <> p["collection"] <> "/" <> p["rkey"]

          created =
            Agent.get_and_update(pds, fn records ->
              {not Map.has_key?(records, uri), Map.put_new(records, uri, p["record"])}
            end)

          if created,
            do: Req.Test.json(conn, %{uri: uri, cid: "test-cid"}),
            else: Plug.Conn.send_resp(conn, 400, "exists")

        "/xrpc/com.atproto.repo.getRecord" ->
          [{uri, record}] = Agent.get(pds, &Map.to_list/1)
          Req.Test.json(conn, %{uri: uri, cid: "test-cid", value: record})
      end
    end)

    writer = exchange(ctx, "identity posts:write")
    body = %{"article" => %{"url" => "https://publisher.example/articles/42"}}

    assert %{"error" => "invalid_content"} =
             writer |> post("/v1/posts", %{text: "", actor: "other"}) |> json_response(422)

    original = writer |> post("/v1/posts", body) |> json_response(201)
    assert original["cid"] == "test-cid"
    assert writer |> post("/v1/posts", body) |> json_response(201) == original
    assert writer |> post("/v1/posts", %{text: "changed"}) |> json_response(409)

    Rice.Repo.update_all(from(p in "oauth_posts", where: p.user_id == ^ctx.user.id),
      set: [cid: nil]
    )

    assert writer |> post("/v1/posts", body) |> json_response(201) == original
    assert Agent.get(pds, &map_size/1) == 1
  end
end
