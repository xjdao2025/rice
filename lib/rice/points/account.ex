defmodule Rice.Points.Account do
  use Rice.Schema

  schema "point_accounts" do
    belongs_to :point, Rice.Points.Point
    field :owner_type, :string
    field :owner_id, :string
    field :name, :string
    field :purpose, :string, default: "personal"
    field :spend_policy_version, :integer, default: 0
    field :status, :string, default: "active"
    timestamps()
  end
end
