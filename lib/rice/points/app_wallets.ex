defmodule Rice.Points.AppWallets do
  @moduledoc "Pre-funded, independently credentialed wallets. Campaign rules belong to the caller."
  import Ecto.Query
  alias Rice.{Repo, Points, Tsid}
  alias Rice.Points.{Transaction, WalletAccounts, Recipient, Account}

  @fields ~w(id name owner_id point_id wallet_id budget distributed active closed refunded starts_at expires_at)a
  @max 9_007_199_254_740_991

  @spec register(String.t(), map()) :: {:ok, map()} | {:error, term()}
  def register(owner, %{"point_id" => point, "name" => name, "budget" => budget} = params)
      when is_binary(point) and is_binary(name) and byte_size(name) in 1..80 and
             is_integer(budget) and budget in 1..@max do
    start = params["starts_at"]
    stop = params["expires_at"]

    with true <- is_nil(start) or (is_integer(start) and start in 0..@max),
         true <-
           is_nil(stop) or
             (is_integer(stop) and stop <= @max and
                stop > max(start || 0, System.system_time(:second))),
         {:ok, digest} <- parse_digest(params["credential_digest"]) do
      open(owner, point, name, budget, nil, %{
        generic: true,
        starts_at: start,
        expires_at: stop,
        digest: digest
      })
    else
      _ -> {:error, :invalid_registration}
    end
  end

  def register(_, _), do: {:error, :invalid_registration}

  defp parse_digest(nil), do: {:ok, nil}

  defp parse_digest(hex) when is_binary(hex) and byte_size(hex) == 64,
    do: Base.decode16(hex, case: :mixed)

  defp parse_digest(_), do: :error

  @doc false
  @spec open(String.t(), String.t(), String.t(), pos_integer(), pos_integer() | nil, map()) ::
          {:ok, map()} | {:error, term()}
  def open(owner, point, name, budget, amount, opts) do
    if Tsid.valid?(point) do
      Repo.transaction(fn ->
        payer = unwrap(WalletAccounts.fetch(point, owner))
        unless payer.purpose == "personal", do: Repo.rollback(:invalid_payer)
        wallet = unwrap(WalletAccounts.create(point, owner, name, "business"))
        id = Tsid.generate()
        key = if opts[:digest], do: nil, else: credential(opts[:generic])

        row = %{
          id: id,
          owner_id: owner,
          point_id: point,
          wallet_id: wallet.id,
          name: String.trim(name),
          digest: opts[:digest] || digest(key),
          budget: budget,
          amount: amount
        }

        row = Map.merge(row, Map.delete(opts, :digest))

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

  @spec list(String.t()) :: [map()]
  def list(owner),
    do:
      Repo.all(
        from a in "faucet_apps",
          where: a.generic and a.owner_id == ^owner,
          select: map(a, ^@fields)
      )

  @spec current(String.t()) :: {:ok, map()} | {:error, atom()}
  def current(key) do
    hash = digest(key)

    case Repo.one(
           from(a in "faucet_apps",
             where: a.generic and a.digest == ^hash,
             select: map(a, ^@fields)
           ),
           log: false
         ) do
      nil -> {:error, :invalid_credential}
      app -> {:ok, app}
    end
  end

  defp locked(wallet, auth) do
    app =
      Repo.one(
        from(a in "faucet_apps",
          where: a.generic and a.wallet_id == ^wallet,
          select: map(a, ^[:digest | @fields]),
          lock: "FOR UPDATE"
        ),
        log: false
      )

    case auth do
      {:owner, owner} ->
        unless app && app.owner_id == owner, do: Repo.rollback(:not_found)

      {:key, key} ->
        unless app && Plug.Crypto.secure_compare(app.digest, digest(key)),
          do: Repo.rollback(:invalid_credential)
    end

    app
  end

  @spec transfer(String.t(), String.t(), map()) :: {:ok, map()} | {:error, term()}
  def transfer(
        wallet,
        key,
        %{"recipient_id" => user, "amount" => amount, "idempotency_key" => ref} = params
      )
      when is_binary(user) and is_integer(amount) and amount in 1..@max and is_binary(ref) and
             byte_size(ref) in 1..128 do
    memo = params["memo"]

    if Tsid.valid?(user) and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9:._-]*\z/, ref) and
         (is_nil(memo) or (is_binary(memo) and byte_size(memo) <= 512)) do
      Repo.transaction(fn ->
        app = locked(wallet, {:key, key})

        tx =
          Repo.get_by(Transaction,
            point_id: app.point_id,
            kind: "transfer",
            idempotency_scope: wallet,
            idempotency_key: ref
          )

        if tx do
          replay(app, tx, user, amount, memo)
        else
          now = System.system_time(:second)

          cond do
            not app.active -> Repo.rollback(:inactive_wallet)
            app.starts_at && now < app.starts_at -> Repo.rollback(:not_started)
            app.expires_at && now >= app.expires_at -> Repo.rollback(:expired)
            amount > app.budget - app.distributed -> Repo.rollback(:budget_exhausted)
            true -> :ok
          end

          unwrap(Rice.Accounts.require_active_user(app.owner_id))
          recipient = unwrap(WalletAccounts.ensure_recipient(app.point_id, user))
          unless recipient.purpose == "personal", do: Repo.rollback(:invalid_recipient)

          posted =
            unwrap(
              Points.transfer(%{
                payer_account_id: wallet,
                actor_id: app.owner_id,
                source_app_id: app.id,
                reference_type: "app_wallet",
                reference_id: user,
                private_note: memo,
                idempotency_key: ref,
                recipients: [%{account_id: recipient.id, amount: amount}]
              })
            )

          Repo.update_all(from(a in "faucet_apps", where: a.id == ^app.id),
            inc: [distributed: amount]
          )

          receipt(posted, user, amount)
        end
      end)
    else
      {:error, :invalid_request}
    end
  end

  def transfer(_, _, _), do: {:error, :invalid_request}

  # Resolve before balance checks, even after expiry or a change of default account.
  defp replay(app, tx, user, amount, memo) do
    attributed =
      tx.reference_type == "app_wallet" and tx.reference_id == user and tx.source_app_id == app.id

    legacy =
      is_nil(tx.reference_type) and tx.source_app_id in [nil, app.id] and
        Repo.exists?(
          from c in "faucet_claims",
            where: c.app_id == ^app.id and c.transaction_id == ^tx.id and c.user_id == ^user
        )

    unless (attributed or legacy) and tx.private_note == memo and tx.actor_id == app.owner_id and
             Repo.exists?(
               from r in Recipient,
                 join: a in Account,
                 on: a.id == r.account_id,
                 where:
                   r.transaction_id == ^tx.id and r.amount == ^amount and a.owner_type == "user" and
                     a.owner_id == ^user
             ),
           do: Repo.rollback(:idempotency_conflict)

    receipt(tx, user, amount)
  end

  defp receipt(tx, user, amount), do: %{transaction_id: tx.id, recipient_id: user, amount: amount}

  @spec manage(String.t(), {:owner | :key, String.t()}, :rotate | :pause | :close) ::
          {:ok, map()} | {:error, term()}
  def manage(wallet, auth, action) do
    Repo.transaction(fn ->
      app = locked(wallet, auth)
      q = from a in "faucet_apps", where: a.id == ^app.id

      case action do
        :close ->
          refund = app.budget - app.distributed

          if not app.closed do
            if refund > 0 do
              funding =
                Repo.one!(
                  from t in Transaction,
                    join: r in Recipient,
                    on: r.transaction_id == t.id,
                    where:
                      t.point_id == ^app.point_id and t.kind == "transfer" and
                        r.account_id == ^wallet and
                        t.actor_id == ^app.owner_id and t.idempotency_key == ^("fund:" <> app.id) and
                        r.amount == ^app.budget
                )

              Repo.get_by!(Account,
                id: funding.idempotency_scope,
                owner_type: "user",
                owner_id: app.owner_id,
                purpose: "personal"
              )

              unwrap(
                Points.transfer(%{
                  payer_account_id: wallet,
                  actor_id: app.owner_id,
                  source_app_id: app.id,
                  reference_type: "app_refund",
                  reference_id: app.id,
                  idempotency_key: "_refund:" <> app.id,
                  recipients: [%{account_id: funding.idempotency_scope, amount: refund}]
                })
              )
            end

            Repo.update_all(q, set: [closed: true, active: false, refunded: refund])
          end

          %{closed: true, refunded: refund}

        _ when app.closed ->
          Repo.rollback(:inactive_wallet)

        :pause ->
          Repo.update_all(q, set: [active: false])
          %{active: false}

        :rotate ->
          key = credential(true)
          Repo.update_all(q, [set: [digest: digest(key)]], log: false)
          %{credential: key}
      end
    end)
  end

  defp unwrap(:ok), do: :ok
  defp unwrap({:ok, value}), do: value
  defp unwrap({:error, reason}), do: Repo.rollback(reason)

  defp credential(generic),
    do:
      if(generic, do: "wallet_", else: "faucet_") <>
        Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  defp digest(key), do: :crypto.hash(:sha256, key)
end
