defmodule Rice.Admin.Catalog do
  @moduledoc """
  后台维护的四种"有序清单":应用入口、轮播位、公告、节点。

  它们的后台操作长得一模一样(增改删 + 排序),所以增删改共用同一段代码,
  差异只在 schema 和预加载。core 那边是 4 × 6 = 24 个动词式接口,
  内容基本重复。

  排序单独一个动作:core 的 `/sort` 传一个 id 数组,整表重排 ——
  这里保留同样的语义(整份顺序覆盖),但在一个事务里做,
  不会出现"排到一半"的中间状态。
  """
  import Ecto.Query

  alias Rice.Community.Node
  alias Rice.Content.{Announcement, App, Banner}
  alias Rice.Repo

  @type kind :: :apps | :banners | :announcements | :nodes
  @type item :: App.t() | Banner.t() | Announcement.t() | Node.t()

  @resources %{
    apps: {App, [:logo]},
    banners: {Banner, [:image]},
    announcements: {Announcement, [:attachment]},
    nodes: {Node, [:logo, user: :avatar]}
  }

  @spec list(kind()) :: [item()]
  def list(kind) do
    {schema, preloads} = fetch_resource(kind)

    Repo.all(from r in schema, order_by: [asc: r.position, asc: r.id], preload: ^preloads)
  end

  @spec fetch(kind(), String.t()) :: {:ok, item()} | {:error, :not_found}
  def fetch(kind, id) do
    {schema, preloads} = fetch_resource(kind)
    Repo.fetch(from(r in schema, preload: ^preloads), id)
  end

  @spec create(kind(), map()) :: {:ok, item()} | {:error, Ecto.Changeset.t()}
  def create(kind, attrs) do
    {schema, preloads} = fetch_resource(kind)

    struct(schema)
    |> schema.changeset(with_default_position(kind, attrs))
    |> persist(kind, :insert)
    |> Repo.preload_ok(preloads)
  end

  @spec update(kind(), String.t(), map()) ::
          {:ok, item()} | {:error, :not_found | Ecto.Changeset.t()}
  def update(kind, id, attrs) do
    {schema, preloads} = fetch_resource(kind)

    with {:ok, record} <- fetch(kind, id) do
      record |> schema.changeset(attrs) |> persist(kind, :update) |> Repo.preload_ok(preloads)
    end
  end

  # Binding an owner and retiring that account must not race. Do not take a
  # financial User row lock here; the lifecycle advisory lock has its own order.
  defp persist(changeset, :nodes, operation) do
    Repo.transaction(fn ->
      owner = Ecto.Changeset.get_change(changeset, :user_id)

      if (changeset.valid? and owner) && Rice.Accounts.require_active_user(owner) != :ok do
        Repo.rollback(Ecto.Changeset.add_error(changeset, :user_id, "负责人账号不存在或已停用"))
      end

      case apply(Repo, operation, [changeset]) do
        {:ok, node} -> node
        {:error, invalid} -> Repo.rollback(invalid)
      end
    end)
  end

  defp persist(changeset, :banners, operation) do
    image_id = Ecto.Changeset.get_change(changeset, :image_id)

    with true <- changeset.valid? and is_binary(image_id),
         {:ok, image} <- Rice.Files.fetch_attachment(image_id),
         false <-
           Enum.all?(
             Rice.Thumbs.banner_widths(image),
             &match?({:ok, _, _}, Rice.Thumbs.banner(image, &1))
           ) do
      {:error, Ecto.Changeset.add_error(changeset, :image_id, "轮播缩略图生成失败，请检查图片后重试")}
    else
      _ -> apply(Repo, operation, [changeset])
    end
  end

  defp persist(changeset, _kind, operation), do: apply(Repo, operation, [changeset])

  @spec delete(kind(), String.t()) :: {:ok, item()} | {:error, :not_found | Ecto.Changeset.t()}
  def delete(kind, id) do
    with {:ok, record} <- fetch(kind, id), do: Repo.delete(record)
  end

  @doc """
  按给定的 id 顺序整体重排。事务内做完 —— 排到一半失败会整体回滚,
  不会留下一份半新半旧的顺序。

  没出现在列表里的记录不动;列表里不存在的 id 直接报错,免得静默吞掉笔误。
  """
  @spec reorder(kind(), term()) ::
          {:ok, :ok} | {:error, :invalid_ids | {:unknown_ids, [String.t()]}}
  def reorder(kind, ids) when is_list(ids) and length(ids) <= 10_000 do
    if Enum.all?(ids, &Rice.Tsid.valid?/1) and length(Enum.uniq(ids)) == length(ids),
      do: reorder_valid(kind, ids),
      else: {:error, :invalid_ids}
  end

  def reorder(_kind, _), do: {:error, :invalid_ids}

  defp reorder_valid(kind, ids) do
    {schema, _} = fetch_resource(kind)

    Repo.transaction(fn ->
      existing = Repo.all(from r in schema, where: r.id in ^ids, select: r.id) |> MapSet.new()

      case Enum.reject(ids, &MapSet.member?(existing, &1)) do
        [] ->
          ids
          |> Enum.with_index()
          |> Enum.each(fn {id, index} ->
            Repo.update_all(from(r in schema, where: r.id == ^id), set: [position: index])
          end)

          :ok

        missing ->
          Repo.rollback({:unknown_ids, missing})
      end
    end)
  end

  # 新建的排到最后 —— core 是新的排最前,但后台列表本来就是拖拽排序的,
  # 追加到末尾更符合"我刚加了一个"的直觉。
  defp with_default_position(kind, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    if Map.has_key?(attrs, "position") do
      attrs
    else
      {schema, _} = fetch_resource(kind)
      next = (Repo.aggregate(schema, :max, :position) || -1) + 1
      Map.put(attrs, "position", next)
    end
  end

  defp fetch_resource(kind), do: Map.fetch!(@resources, kind)
end
