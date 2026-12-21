defmodule Rice.Points.WalletAccounts do
  @moduledoc "Looks up and provisions owner wallets for the migrated Rice asset."

  import Ecto.Query

  alias Rice.Accounts.User
  alias Rice.Community.Node
  alias Rice.Points.Account
  alias Rice.{Repo, Tsid}

  @type owner :: String.t() | {:node, String.t()}

  @doc "Finds an existing owner wallet."
  @spec fetch(String.t(), owner()) :: {:ok, Account.t()} | {:error, :account_not_found}
  def fetch(point_id, owner) do
    {type, id} = owner_key(owner)

    account =
      Repo.one(
        from a in Account,
          join: d in "point_account_defaults",
          on: d.account_id == a.id,
          where: d.point_id == ^point_id and d.owner_type == ^type and d.owner_id == ^id,
          select: a
      ) ||
        Repo.one(
          from a in Account,
            where: a.point_id == ^point_id and a.owner_type == ^type and a.owner_id == ^id,
            order_by: [asc: a.id],
            limit: 1
        )

    case account do
      nil -> {:error, :account_not_found}
      account -> {:ok, account}
    end
  end

  @doc "Creates a zero-balance wallet for an existing eligible owner on first receipt."
  @spec ensure_recipient(String.t(), owner()) ::
          {:ok, Account.t()} | {:error, :recipient_not_found}
  def ensure_recipient(point_id, owner) do
    {type, id} = owner_key(owner)

    if is_binary(id) and Tsid.valid?(id) and eligible?(type, id) do
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
          "point-wallet:" <> point_id <> ":" <> type <> ":" <> id
        ])

        account =
          case fetch(point_id, owner) do
            {:ok, account} -> account
            _ -> Repo.insert!(%Account{point_id: point_id, owner_type: type, owner_id: id})
          end

        Repo.insert_all(
          "point_account_defaults",
          [
            %{point_id: point_id, owner_type: type, owner_id: id, account_id: account.id}
          ],
          on_conflict: :nothing
        )

        Repo.insert!(%Rice.Points.Balance{account_id: account.id, owner_type: type},
          on_conflict: :nothing,
          conflict_target: [:account_id]
        )

        account
      end)
    else
      {:error, :recipient_not_found}
    end
  end

  @doc "Creates an independent personal or business wallet after establishing the default."
  @spec create(String.t(), String.t(), String.t(), String.t()) ::
          {:ok, Account.t()} | {:error, atom()}
  def create(point_id, user_id, name, purpose)
      when is_binary(name) and purpose in ["personal", "business"] do
    if String.trim(name) == "" or String.length(name) > 80 do
      {:error, :invalid_account}
    else
      Repo.transaction(fn ->
        case ensure_recipient(point_id, user_id) do
          {:ok, _} -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end

        account =
          Repo.insert!(%Account{
            point_id: point_id,
            owner_type: "user",
            owner_id: user_id,
            name: String.trim(name),
            purpose: purpose
          })

        Repo.insert!(%Rice.Points.Balance{account_id: account.id, owner_type: "user"})
        account
      end)
    end
  end

  def create(_, _, _, _), do: {:error, :invalid_account}

  defp eligible?("user", id),
    do:
      Repo.exists?(
        from u in User, where: u.id == ^id and is_nil(u.disabled_at) and is_nil(u.deleted_at)
      )

  defp eligible?("node", id), do: Repo.exists?(from n in Node, where: n.id == ^id)

  defp owner_key({:node, id}), do: {"node", id}
  defp owner_key(id), do: {"user", id}
end
