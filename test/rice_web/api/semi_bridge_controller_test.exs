defmodule RiceWeb.Api.SemiBridgeControllerTest do
  use RiceWeb.ConnCase, async: false

  @path "/api/semi/wallet"
  @secret "test-bridge-secret"

  setup do
    previous = Application.get_env(:rice, :semi_bridge)
    Application.put_env(:rice, :semi_bridge, secret: @secret)
    on_exit(fn -> restore_env(:semi_bridge, previous) end)
    :ok
  end

  defp restore_env(key, nil), do: Application.delete_env(:rice, key)
  defp restore_env(key, value), do: Application.put_env(:rice, key, value)

  defp signed_post(conn, payload, opts \\ []) do
    raw = Jason.encode!(payload)
    path = Keyword.get(opts, :path, @path)
    ts = Keyword.get(opts, :timestamp, System.system_time(:second))
    secret = Keyword.get(opts, :secret, @secret)
    default_sig = Rice.SemiBridge.sign(secret, "POST", path, raw, ts)
    sig = Keyword.get(opts, :signature, default_sig)

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-semi-timestamp", to_string(ts))
    |> put_req_header("x-semi-signature", sig)
    |> post(path, raw)
  end

  defp link!(user, semi_sub) do
    {:ok, _} =
      Rice.Accounts.create_link(%{
        semi_sub: semi_sub,
        did: user.did,
        handle: user.handle,
        account_password_ciphertext: "ciphertext"
      })
  end

  test "已绑定用户返回可用和冻结稻米" do
    user = user_fixture()

    user =
      Rice.Repo.update!(Ecto.Changeset.change(user, grain_balance: 120, grain_frozen_balance: 30))

    link!(user, "semi-user-1")

    assert %{"data" => %{"linked" => true, "balance" => 120, "frozen" => 30}} =
             build_conn() |> signed_post(%{semi_sub: "semi-user-1"}) |> json_response(200)
  end

  test "未绑定返回 linked false 且不建号" do
    before = Rice.Repo.aggregate(Rice.Accounts.User, :count, :id)

    assert %{"data" => %{"linked" => false}} =
             build_conn() |> signed_post(%{semi_sub: "unlinked"}) |> json_response(200)

    assert Rice.Repo.aggregate(Rice.Accounts.User, :count, :id) == before
  end

  test "已禁用用户按未绑定处理" do
    user = user_fixture()
    Rice.Repo.update!(Ecto.Changeset.change(user, disabled_at: DateTime.utc_now()))
    link!(user, "semi-disabled")

    assert %{"data" => %{"linked" => false}} =
             build_conn() |> signed_post(%{semi_sub: "semi-disabled"}) |> json_response(200)
  end

  test "缺参数或空 semi_sub 返回 422" do
    assert build_conn() |> signed_post(%{semi_sub: "  "}) |> json_response(422)
    assert build_conn() |> signed_post(%{}) |> json_response(422)
  end

  test "签名错误返回 401" do
    assert build_conn()
           |> signed_post(%{semi_sub: "x"}, signature: "deadbeef")
           |> json_response(401)
  end

  test "时间戳过期返回 401" do
    stale = System.system_time(:second) - 301
    assert build_conn() |> signed_post(%{semi_sub: "x"}, timestamp: stale) |> json_response(401)
  end

  test "旧密钥仍在轮换窗口内可用" do
    Application.put_env(:rice, :semi_bridge, secret: "new-secret", previous_secret: "old-secret")

    assert build_conn()
           |> signed_post(%{semi_sub: "x"}, secret: "old-secret")
           |> json_response(200)
  end

  test "未配置密钥返回 503" do
    Application.put_env(:rice, :semi_bridge, [])

    assert build_conn()
           |> signed_post(%{semi_sub: "x"})
           |> json_response(503)
  end
end
