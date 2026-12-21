defmodule RiceWeb.Api.BannerThumbnailTest do
  use RiceWeb.ConnCase, async: false
  alias Vix.Vips.{Image, Operation}

  @tag :tmp_dir
  test "后台设置和换图生成两档，公开接口复用缓存，坏图不覆盖原设置", %{tmp_dir: root} do
    previous = for key <- [:storage_root, :storage], do: {key, Application.fetch_env!(:rice, key)}
    Application.put_env(:rice, :storage_root, root)
    Application.put_env(:rice, :storage, Rice.Files.Storage.Local)

    on_exit(fn ->
      Enum.each(previous, fn {key, value} -> Application.put_env(:rice, key, value) end)
    end)

    {_, token} = admin_with_token()

    new_image = fn bytes ->
      {:ok, file} =
        Rice.Files.create_attachment(
          bytes,
          %{kind: "image", filename: "banner.png", content_type: "image/png"},
          nil
        )

      file
    end

    {:ok, image} = Operation.black(800, 400)
    {:ok, png} = Image.write_to_buffer(image, ".png")
    first = new_image.(png)
    second = new_image.(png)

    %{"data" => banner} =
      build_conn()
      |> authed(token)
      |> post("/api/admin/banners", %{image_id: first.id})
      |> json_response(201)

    path = "/api/admin/banners/#{banner["id"]}"

    for file <- [first, second] do
      if file == second,
        do:
          build_conn()
          |> authed(token)
          |> patch(path, %{image_id: second.id})
          |> json_response(200)

      %{"data" => [%{"thumbnails" => variants}]} =
        build_conn() |> get("/api/banners") |> json_response(200)

      assert Enum.map(variants, & &1["width"]) == [400, 750]
      assert length(Path.wildcard(Path.join(root, "thumbs/banners/#{file.id}/*.webp"))) == 2
      # 已生成的两档无需再读取原图。
      File.rm!(Path.join(root, file.storage_key))

      for %{"width" => width, "url" => url} <- variants do
        assert url == "/api/attachments/#{file.id}/banner/#{width}.webp"
        conn = get(build_conn(), url)
        assert get_resp_header(conn, "content-type") == ["image/webp"]
        assert {:ok, decoded} = Image.new_from_buffer(response(conn, 200))
        assert {Image.width(decoded), Image.height(decoded)} == {width, div(width, 2)}
      end
    end

    broken = new_image.("invalid")
    build_conn() |> authed(token) |> patch(path, %{image_id: broken.id}) |> json_response(422)
    assert [%{image_id: id}] = Rice.Content.list_banners()
    assert id == second.id
  end
end
