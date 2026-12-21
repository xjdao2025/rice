defmodule Rice.Repo.Migrations.EnableMultiplePointAccounts do
  use Ecto.Migration

  def up do
    drop unique_index(:point_accounts, [:point_id, :owner_type, :owner_id])

    create unique_index(:point_accounts, [:point_id, :owner_type, :owner_id],
             where: "owner_type IN ('node', 'system')",
             name: :point_non_user_owner_unique
           )
  end

  def down do
    raise "Multi-account data requires a compatible release; do not restore the old unique index"
  end
end
