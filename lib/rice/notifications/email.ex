defmodule Rice.Notifications.Email do
  @moduledoc "通过 Resend HTTPS API 发送验证码邮件。"
  @behaviour Rice.Notifications

  import Swoosh.Email
  require Logger

  @impl true
  def send_sms(_region, _phone, _text), do: {:error, :email_channel_only}

  @impl true
  def send_email(address, subject, body) do
    cfg = Application.get_env(:rice, __MODULE__, [])

    email =
      new()
      |> to(address)
      |> from({cfg[:sender_name] || "乡建DAO", cfg[:sender_address]})
      |> subject(subject)
      # 正文是我们自己拼的验证码文案,没有用户输入,不需要转义
      |> html_body("<p>#{body}</p>")
      |> text_body(body)
      |> put_private(:client_options,
        retry: false,
        connect_options: [timeout: 4_000],
        receive_timeout: 8_000,
        pool_timeout: 3_000
      )

    case Rice.Mailer.deliver(email) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.error("[Resend] 验证邮件发送失败")
        {:error, {:resend, reason}}
    end
  end
end
