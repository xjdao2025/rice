defmodule Rice.SemiBridgeTest do
  use ExUnit.Case, async: false

  alias Rice.SemiBridge

  # 与 SEMI (Rails) 端 rice_bridge_client_test.rb 里的固定向量保持一致。
  @secret "test-bridge-secret"
  @path "/api/semi/wallet"
  @body ~s({"semi_sub":"3n5a5ihucklbq"})
  @timestamp 1_700_000_000
  @signature "c7e5d2de1200ba2c85cf60023ecdd4870cac8b4d0cd99ac6314bde363b787618"

  setup do
    previous = Application.get_env(:rice, :semi_bridge)
    Application.put_env(:rice, :semi_bridge, secret: @secret)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:rice, :semi_bridge)
        value -> Application.put_env(:rice, :semi_bridge, value)
      end
    end)

    :ok
  end

  test "sign/5 与 SEMI 端固定向量一致" do
    assert SemiBridge.sign(@secret, "POST", @path, @body, @timestamp) == @signature
  end

  test "verify_signature/6 接受固定向量" do
    assert :ok ==
             SemiBridge.verify_signature(
               "POST",
               @path,
               @body,
               to_string(@timestamp),
               @signature,
               @timestamp
             )
  end

  test "verify_signature/6 拒绝篡改后的 body" do
    assert {:error, :invalid_signature} ==
             SemiBridge.verify_signature(
               "POST",
               @path,
               @body <> " ",
               to_string(@timestamp),
               @signature,
               @timestamp
             )
  end
end
