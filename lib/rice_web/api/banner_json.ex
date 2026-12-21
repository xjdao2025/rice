defmodule RiceWeb.Api.BannerJSON do
  alias RiceWeb.Api.AttachmentJSON

  def index(%{banners: banners}), do: %{data: Enum.map(banners, &data/1)}

  def data(banner) do
    %{
      id: banner.id,
      url: banner.url,
      position: banner.position,
      image: AttachmentJSON.embed(banner.image),
      thumbnails:
        Enum.map(Rice.Thumbs.banner_widths(banner.image), fn width ->
          %{width: width, url: "/api/attachments/#{banner.image.id}/banner/#{width}.webp"}
        end)
    }
  end
end
