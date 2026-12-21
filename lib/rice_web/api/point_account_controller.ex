defmodule RiceWeb.Api.PointAccountController do
  use RiceWeb, :controller
  import Ecto.Query
  alias Rice.{Repo, Tsid}
  alias Rice.Points.{Account, Balance, Point, WalletAccounts}

  def index(conn, _) do
    uid = conn.assigns.current_user.id

    data =
      Repo.all(
        from a in Account,
          join: p in Point,
          on: p.id == a.point_id,
          left_join: b in Balance,
          on: b.account_id == a.id,
          left_join: d in "point_account_defaults",
          on: d.account_id == a.id,
          where: a.owner_type == "user" and a.owner_id == ^uid,
          order_by: [asc: p.code, asc: a.id],
          select: %{
            id: a.id,
            point_id: a.point_id,
            code: p.code,
            name: a.name,
            purpose: a.purpose,
            status: a.status,
            point_status: p.status,
            is_default: not is_nil(d.account_id),
            available: fragment("coalesce(?, 0)::text", b.available),
            held: fragment("coalesce(?, 0)::text", b.held)
          }
      )

    reply(conn, %{
      data:
        Enum.map(
          data,
          &Map.put(&1, :is_rice, &1.point_id == Rice.Points.LegacyCutover.point_id())
        )
    })
  end

  def create(conn, %{"point_id" => pid, "name" => name, "purpose" => purpose}) do
    if is_binary(pid) and Tsid.valid?(pid) and
         Repo.exists?(from p in Point, where: p.id == ^pid and p.status == "active") do
      case WalletAccounts.create(pid, conn.assigns.current_user.id, name, purpose) do
        {:ok, a} -> conn |> put_status(:created) |> reply(%{data: %{id: a.id}})
        {:error, _} -> invalid(conn)
      end
    else
      invalid(conn)
    end
  end

  def create(conn, _), do: invalid(conn)

  def update(conn, %{"id" => id, "name" => name}) when is_binary(name) do
    mutate(conn, id, fn account ->
      if String.trim(name) == "" or String.length(name) > 80, do: Repo.rollback(:invalid)
      Repo.update!(Ecto.Changeset.change(account, name: String.trim(name)))
    end)
  end

  def update(conn, _), do: invalid(conn)

  def default(conn, %{"point_id" => pid, "account_id" => id}) do
    mutate(conn, id, fn account ->
      if account.point_id != pid or account.purpose != "personal" or account.status != "active",
        do: Repo.rollback(:invalid)

      Repo.insert_all(
        "point_account_defaults",
        [
          %{point_id: pid, owner_type: "user", owner_id: account.owner_id, account_id: account.id}
        ],
        on_conflict: [set: [account_id: account.id]],
        conflict_target: [:point_id, :owner_type, :owner_id]
      )

      account
    end)
  end

  def default(conn, _), do: invalid(conn)

  defp mutate(conn, id, action) do
    uid = conn.assigns.current_user.id

    if is_binary(id) and Tsid.valid?(id) do
      result =
        Repo.transaction(fn ->
          Repo.one(from u in Rice.Accounts.User, where: u.id == ^uid, lock: "FOR UPDATE")

          account =
            Repo.one(
              from a in Account,
                where: a.id == ^id and a.owner_type == "user" and a.owner_id == ^uid,
                lock: "FOR UPDATE"
            ) || Repo.rollback(:not_found)

          action.(account)
        end)

      case result do
        {:ok, a} -> reply(conn, %{data: %{id: a.id}})
        {:error, :not_found} -> conn |> put_status(:not_found) |> reply(%{error: "not_found"})
        _ -> invalid(conn)
      end
    else
      invalid(conn)
    end
  end

  defp invalid(conn),
    do: conn |> put_status(:unprocessable_entity) |> reply(%{error: "invalid_account"})

  defp reply(conn, body), do: conn |> put_resp_header("cache-control", "no-store") |> json(body)
end
