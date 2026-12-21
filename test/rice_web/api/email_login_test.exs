defmodule RiceWeb.Api.EmailLoginTest do
  use RiceWeb.ConnCase, async: false
  import Mox
  setup :verify_on_exit!
  @email "otp@example.com"

  setup do
    Application.put_env(:rice, :email_login_secret, Base.encode16(:crypto.strong_rand_bytes(32)))
    Application.put_env(:rice, :email_login_url, "http://127.0.0.1:3200")

    on_exit(fn ->
      Application.delete_env(:rice, :email_login_secret)
      Application.delete_env(:rice, :email_login_url)
    end)

    %{user: user_fixture(%{email: @email})}
  end

  defp send_code(conn) do
    expect(Rice.NotificationsMock, :send_email, fn @email, _, body ->
      [code] = Regex.run(~r/[0-9]{6}/, body)
      send(self(), {:code, code})
      :ok
    end)

    assert response(
             post(conn, "/api/verification_codes", %{
               channel: "email",
               purpose: "login",
               email: " OTP@example.com "
             }),
             204
           ) == ""

    assert_received {:code, code}
    code
  end

  defp login(conn, code), do: post(conn, "/api/session/email", %{email: @email, code: code})

  test "issues both sessions once", %{conn: conn, user: user} do
    code = send_code(conn)

    expect(Rice.PDSMock, :create_email_session, fn did ->
      assert did == user.did
      {:ok, %{"did" => did, "handle" => user.handle, "accessJwt" => "acc", "refreshJwt" => "ref"}}
    end)

    assert %{"data" => %{"token" => token, "user" => %{"id" => id}}} =
             json_response(login(conn, code), 200)

    assert is_binary(token) and id == user.id
    json_response(login(conn, code), 401)
  end

  test "rejects SMS, never delivers to unbound email, and enforces cooldown", %{conn: conn} do
    json_response(
      post(conn, "/api/verification_codes", %{
        channel: "sms",
        purpose: "login",
        phone: "13800000000"
      }),
      422
    )

    assert {:ok, _} = Rice.Accounts.send_verification_code("email", "other@example.com", "login")
    send_code(conn)

    assert {:error, :too_many_requests} =
             Rice.Accounts.send_verification_code("email", @email, "login")
  end

  test "never delivers login codes to migrated PDS placeholders" do
    for domain <- ~w(web5.xjdao.xyz web5.xjdao.net) do
      email = "restored@" <> domain
      user_fixture(%{email: email})

      assert {:ok, %{purpose: "login:none"}} =
               Rice.Accounts.send_verification_code("email", email, "login")
    end
  end

  test "locks out guesses", %{conn: conn} do
    code = send_code(conn)
    wrong = if code == "123456", do: "234567", else: "123456"

    for _ <- 1..Rice.Accounts.VerificationCode.max_attempts(),
        do: json_response(login(conn, wrong), 401)

    json_response(login(conn, code), 401)
  end

  test "expired codes fail", %{conn: conn} do
    code = send_code(conn)

    Rice.Repo.update_all(Rice.Accounts.VerificationCode,
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
    )

    json_response(login(conn, code), 401)
  end

  test "rejects mismatched PDS identity and burns the code", %{conn: conn} do
    code = send_code(conn)

    expect(Rice.PDSMock, :create_email_session, fn _ ->
      {:ok,
       %{
         "did" => "did:plc:other",
         "handle" => "other",
         "accessJwt" => "acc",
         "refreshJwt" => "ref"
       }}
    end)

    json_response(login(conn, code), 503)
    json_response(login(conn, code), 401)
  end

  test "no remote service allowed", %{conn: conn} do
    Application.put_env(:rice, :email_login_url, "https://example.com")

    assert {:error, :channel_not_configured} =
             Rice.Accounts.send_verification_code("email", @email, "login")

    json_response(login(conn, "123456"), 503)
  end
end
