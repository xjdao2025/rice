defmodule RiceWeb.Api.Admin.PointController do
  use RiceWeb, :controller
  plug :require_superuser

  defp require_superuser(conn, opts), do: RiceWeb.Api.Admin.Auth.require_superuser(conn, opts)
  import Ecto.Query
  alias Rice.{Repo, Tsid}
  alias Rice.Points.{Point, Issuers}

  def index(conn, _) do
    points = Repo.all(from p in Point, order_by: [desc: p.id], limit: 200)
    reply(conn, %{data: Enum.map(points, &metadata/1)})
  end

  def create(conn, %{
        "community_id" => community,
        "code" => code,
        "threshold" => threshold,
        "signers" => signers,
        "supply_cap" => cap
      })
      when is_binary(community) and is_binary(code) and is_integer(threshold) and is_list(signers) do
    code = String.upcase(String.trim(code))

    parsed_cap =
      case cap do
        nil ->
          nil

        value when is_binary(value) ->
          case Integer.parse(value) do
            {n, ""} when n >= 0 -> n
            _ -> :invalid
          end

        _ ->
          :invalid
      end

    valid_signers =
      Enum.all?(signers, fn id ->
        is_binary(id) and Tsid.valid?(id) and
          Repo.exists?(
            from u in Rice.Accounts.User,
              where: u.id == ^id and is_nil(u.disabled_at) and is_nil(u.deleted_at)
          )
      end)

    if community != "" and byte_size(community) <= 255 and
         Regex.match?(~r/^[A-Z][A-Z0-9_]{1,31}$/, code) and
         parsed_cap != :invalid and valid_signers do
      case Issuers.bootstrap(community, code, parsed_cap, threshold, signers) do
        {:ok, point} -> conn |> put_status(:created) |> reply(%{data: metadata(point)})
        _ -> invalid(conn)
      end
    else
      invalid(conn)
    end
  end

  def create(conn, _), do: invalid(conn)

  defp metadata(p),
    do: %{id: p.id, code: p.code, status: p.status, issuer_community_id: p.issuer_community_id}

  defp invalid(conn),
    do: conn |> put_status(:unprocessable_entity) |> reply(%{error: "invalid_point"})

  defp reply(conn, body), do: conn |> put_resp_header("cache-control", "no-store") |> json(body)
end
