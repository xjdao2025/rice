defmodule Rice.Points.Faucets do
  @moduledoc "Fixed-budget application disbursements backed by a dedicated business wallet."
  import Ecto.Query
  alias Rice.{Points, Repo, Tsid}
  alias Rice.Points.WalletAccounts

  @max 9_223_372_036_854_775_807
  @fields [:id, :name, :owner_id, :point_id, :wallet_id, :budget, :distributed, :amount, :active]

  @spec apps(String.t()) :: [map()]
  def apps(owner),
    do: Repo.all(from a in "faucet_apps", where: a.owner_id == ^owner, select: map(a, ^@fields))

  @spec register(String.t(), map()) :: {:ok, map()} | {:error, term()}
  def register(owner, %{
        "point_id" => point,
        "name" => name,
        "budget" => budget,
        "amount" => amount
      })
      when is_binary(point) and is_binary(name) and byte_size(name) in 1..80 and
             is_integer(amount) and is_integer(budget) and amount > 0 and budget >= amount and
             budget <= @max do
    if Tsid.valid?(point) do
      Repo.transaction(fn ->
        payer = unwrap(WalletAccounts.fetch(point, owner))
        wallet = unwrap(WalletAccounts.create(point, owner, name, "business"))
        id = Tsid.generate()
        key = credential()

        row = %{
          id: id,
          owner_id: owner,
          point_id: point,
          wallet_id: wallet.id,
          name: String.trim(name),
          digest: digest(key),
          budget: budget,
          amount: amount
        }

        case Repo.insert_all("faucet_apps", [row], on_conflict: :nothing, log: false) do
          {0, _} -> Repo.rollback(:already_registered)
          _ -> :ok
        end

        unwrap(
          Points.transfer(%{
            payer_account_id: payer.id,
            actor_id: owner,
            source_app_id: id,
            idempotency_key: "fund:" <> id,
            recipients: [%{account_id: wallet.id, amount: budget}]
          })
        )

        %{id: id, wallet_id: wallet.id, credential: key}
      end)
    else
      {:error, :invalid_registration}
    end
  end

  def register(_, _), do: {:error, :invalid_registration}

  @spec manage(String.t(), String.t(), :rotate | :pause) :: {:ok, map()} | {:error, atom()}
  def manage(owner, id, action) do
    key = credential()

    {attrs, response} =
      case action do
        :rotate -> {[digest: digest(key)], %{credential: key}}
        :pause -> {[active: false], %{active: false}}
      end

    case Repo.update_all(
           from(a in "faucet_apps", where: a.id == ^id and a.owner_id == ^owner),
           [set: attrs],
           log: false
         ) do
      {1, _} -> {:ok, response}
      _ -> {:error, :not_found}
    end
  end

  @spec claim(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def claim(id, key, user) do
    Repo.transaction(fn ->
      app =
        Repo.one(
          from(a in "faucet_apps",
            where: a.id == ^id,
            select: map(a, ^[:digest | @fields]),
            lock: "FOR UPDATE"
          ),
          log: false
        )

      unless app && app.active && Plug.Crypto.secure_compare(app.digest, digest(key)),
        do: Repo.rollback(:invalid_credential)

      unless Tsid.valid?(user), do: Repo.rollback(:recipient_not_found)

      receipt =
        Repo.one(
          from c in "faucet_claims",
            where: c.app_id == ^id and c.user_id == ^user,
            select: c.transaction_id
        )

      if receipt do
        %{transaction_id: receipt, amount: app.amount}
      else
        if app.budget - app.distributed < app.amount, do: Repo.rollback(:budget_exhausted)
        recipient = unwrap(WalletAccounts.ensure_recipient(app.point_id, user))

        tx =
          unwrap(
            Points.transfer(%{
              payer_account_id: app.wallet_id,
              actor_id: app.owner_id,
              source_app_id: id,
              idempotency_key: "claim:" <> user,
              recipients: [%{account_id: recipient.id, amount: app.amount}]
            })
          )

        Repo.insert_all("faucet_claims", [%{app_id: id, user_id: user, transaction_id: tx.id}])

        Repo.update_all(from(a in "faucet_apps", where: a.id == ^id),
          inc: [distributed: app.amount]
        )

        %{transaction_id: tx.id, amount: app.amount}
      end
    end)
  end

  defp unwrap({:ok, value}), do: value
  defp unwrap({:error, reason}), do: Repo.rollback(reason)

  defp credential,
    do: "faucet_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  defp digest(key), do: :crypto.hash(:sha256, key)
end
