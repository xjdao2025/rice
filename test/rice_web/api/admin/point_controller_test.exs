defmodule RiceWeb.Api.Admin.PointControllerTest do
  use RiceWeb.ConnCase, async: true

  test "admins or superusers can list and create points", %{conn: conn} do
    {_, user_token} = user_with_token()
    {_, operator_token} = admin_with_token(%{role: "operator"})
    {_, regular_token} = admin_with_token(%{role: "admin", superuser: false})
    {superadmin, admin_token} = admin_with_token(%{role: "operator"})
    Rice.Repo.update!(Ecto.Changeset.change(superadmin, superuser: true))
    regular = put_req_header(conn, "authorization", "Bearer " <> regular_token)
    assert regular |> get("/api/admin/points") |> json_response(200)
    assert regular |> post("/api/admin/points", %{}) |> json_response(422)
    assert conn |> get("/api/admin/points") |> json_response(401)

    assert conn
           |> put_req_header("authorization", "Bearer " <> user_token)
           |> get("/api/admin/points")
           |> json_response(401)

    operator = put_req_header(conn, "authorization", "Bearer " <> operator_token)
    assert operator |> get("/api/admin/points") |> json_response(403)
    assert operator |> post("/api/admin/points", %{}) |> json_response(403)
    admin = put_req_header(conn, "authorization", "Bearer " <> admin_token)
    a = user_fixture()
    b = user_fixture()

    params = %{
      community_id: "test-community",
      code: "SERVICE",
      supply_cap: "10000",
      threshold: 2,
      signers: [a.id, b.id]
    }

    created = admin |> post("/api/admin/points", params) |> json_response(201)
    assert created["data"]["status"] == "draft"
    rows = admin |> get("/api/admin/points") |> json_response(200)
    assert Enum.any?(rows["data"], &(&1["id"] == created["data"]["id"]))
    assert admin |> post("/api/admin/points", %{params | threshold: 1}) |> json_response(422)
  end
end
