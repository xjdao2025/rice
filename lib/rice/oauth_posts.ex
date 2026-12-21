defmodule Rice.OAuthPosts do
  @moduledoc "Publish scoped third-party posts with a durable, create-only PDS record key."
  import Ecto.Query
  alias Rice.{Repo, OAuthProvider}
  @collection "app.bsky.feed.post"

  defp rpc(method), do: Application.fetch_env!(:rice, :pds)[:base_url] <> "/xrpc/" <> method

  def verify_writer(jwt, did) when is_binary(jwt) and byte_size(jwt) in 1..16384 do
    case Req.get(rpc("com.atproto.server.getSession"),
           auth: {:bearer, jwt},
           redirect: false,
           retry: false
         ) do
      {:ok, %{status: 200, body: %{"did" => ^did}}} -> :ok
      _ -> {:error, :invalid_pds_session}
    end
  end

  def verify_writer(_, _), do: {:error, :invalid_pds_session}

  def publish(token, key, body) do
    with {:ok, writer} <- OAuthProvider.writer(token),
         true <-
           is_binary(key) and byte_size(key) in 1..128 and
             Regex.match?(~r/\A[A-Za-z0-9._:-]+\z/, key),
         {:ok, content} <- content(body) do
      q =
        from(p in "oauth_posts",
          where:
            p.client_id == ^writer.client_id and p.user_id == ^writer.user_id and p.key == ^key,
          select: map(p, [:id, :record, :cid])
        )

      case Repo.one(q) do
        nil ->
          with :ok <- Rice.RateLimit.hit({:moderation, writer.user_id}, 120, 3600),
               :ok <- moderate(content) do
            record = Map.put(content, "createdAt", DateTime.utc_now() |> DateTime.to_iso8601())

            Repo.insert_all(
              "oauth_posts",
              [
                %{
                  id: Rice.Tsid.generate(),
                  client_id: writer.client_id,
                  user_id: writer.user_id,
                  key: key,
                  record: record
                }
              ],
              on_conflict: :nothing
            )

            complete(Repo.one!(q), writer, content)
          end

        row ->
          complete(row, writer, content)
      end
    else
      false -> {:error, :invalid_request}
      error -> error
    end
  end

  defp content(body) when is_map(body) do
    text = Map.get(body, "text", "")

    with true <-
           Map.keys(body) -- ["text", "article"] == [] and is_binary(text) and
             String.length(text) <= 300 and byte_size(text) <= 3000,
         {:ok, embed} <- article(body["article"]),
         true <- String.trim(text) != "" or not is_nil(embed) do
      record = %{"$type" => @collection, "text" => text}
      {:ok, if(embed, do: Map.put(record, "embed", embed), else: record)}
    else
      _ -> {:error, :invalid_content}
    end
  end

  defp content(_), do: {:error, :invalid_content}
  defp article(nil), do: {:ok, nil}

  defp article(%{"url" => url} = a) when is_binary(url) and byte_size(url) <= 2048 do
    title = Map.get(a, "title", url)
    desc = Map.get(a, "description", "")

    with true <- Map.keys(a) -- ["url", "title", "description"] == [],
         {:ok, %URI{scheme: "https", host: host, userinfo: nil}}
         when is_binary(host) and host != "" <- URI.new(url),
         true <-
           is_binary(title) and byte_size(title) <= 2048 and is_binary(desc) and
             byte_size(desc) <= 2048 do
      {:ok,
       %{
         "$type" => "app.bsky.embed.external",
         "external" => %{"uri" => url, "title" => title, "description" => desc}
       }}
    else
      _ -> {:error, :invalid_content}
    end
  end

  defp article(_), do: {:error, :invalid_content}

  defp moderate(content) do
    external = get_in(content, ["embed", "external"]) || %{}

    text =
      Enum.join(
        [content["text"], external["title"], external["description"], external["uri"]],
        "\n"
      )

    case Rice.Moderation.check(text, []) do
      :ok -> :ok
      {:blocked, _} -> {:error, :content_blocked}
      _ -> {:error, :moderation_unavailable}
    end
  end

  defp complete(row, writer, content) do
    uri = "at://" <> writer.did <> "/" <> @collection <> "/" <> row.id

    cond do
      Map.delete(row.record, "createdAt") != content ->
        {:error, :idempotency_conflict}

      row.cid ->
        {:ok, result(uri, row.cid)}

      true ->
        params = %{repo: writer.did, collection: @collection, rkey: row.id}

        case Req.post(rpc("com.atproto.repo.createRecord"),
               json: Map.put(params, :record, row.record),
               auth: {:bearer, writer.jwt},
               redirect: false,
               retry: false
             ) do
          {:ok, %{status: 200, body: %{"uri" => ^uri, "cid" => cid}}} ->
            save(row.id, uri, cid)

          response ->
            case Req.get(rpc("com.atproto.repo.getRecord"),
                   params: params,
                   redirect: false,
                   retry: false
                 ) do
              {:ok, %{status: 200, body: %{"uri" => ^uri, "cid" => cid, "value" => value}}}
              when value == row.record ->
                save(row.id, uri, cid)

              _ ->
                write_error(response)
            end
        end
    end
  end

  defp write_error({:ok, %{status: status}}) when status in [401, 403],
    do: {:error, :invalid_token}

  defp write_error(_), do: {:error, :publication_unavailable}

  defp save(id, uri, cid) do
    Repo.update_all(from(p in "oauth_posts", where: p.id == ^id), set: [cid: cid])
    {:ok, result(uri, cid)}
  end

  defp result(uri, cid) do
    origin = Application.get_env(:rice, :post_web_origin, "https://xjdao.net")
    %{uri: uri, cid: cid, post_url: origin <> "/posts?" <> URI.encode_query(%{uri: uri})}
  end
end
