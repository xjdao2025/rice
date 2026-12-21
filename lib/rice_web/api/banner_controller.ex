defmodule RiceWeb.Api.BannerController do
  use RiceWeb, :controller

  action_fallback RiceWeb.Api.FallbackController

  def thumbnail(conn, %{"id" => id, "variant" => variant})
      when variant in ["400.webp", "750.webp"] do
    import Ecto.Query

    with true <- Rice.Tsid.valid?(id),
         true <- Rice.Repo.exists?(from b in Rice.Content.Banner, where: b.image_id == ^id),
         {:ok, image} <- Rice.Files.fetch_attachment(id),
         {width, ".webp"} = Integer.parse(variant),
         {:ok, path, type} <- Rice.Thumbs.banner(image, width) do
      conn
      |> put_resp_content_type(type, nil)
      |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
      |> send_file(200, path)
    else
      _ -> {:error, :not_found}
    end
  end

  def thumbnail(_conn, _params), do: {:error, :not_found}

  def index(conn, _params) do
    render(conn, :index, banners: Rice.Content.list_banners())
  end
end
