defmodule Rice.Repo.Migrations.PreparePointAccountDefaults do
  use Ecto.Migration

  def change do
    alter table(:point_accounts) do
      add :name, :string
      add :purpose, :string, null: false, default: "personal"
      add :spend_policy_version, :bigint, null: false, default: 0
    end

    create constraint(:point_accounts, :point_account_policy_version_nonnegative,
             check: "spend_policy_version >= 0"
           )

    create unique_index(:point_accounts, [:id, :point_id, :owner_type, :owner_id])

    create table(:point_account_defaults, primary_key: false) do
      add :point_id, :string, null: false, primary_key: true
      add :owner_type, :string, null: false, primary_key: true
      add :owner_id, :string, null: false, primary_key: true
      add :account_id, :string, null: false
    end

    execute """
            ALTER TABLE point_account_defaults ADD CONSTRAINT point_account_defaults_account_fkey
            FOREIGN KEY (account_id, point_id, owner_type, owner_id)
            REFERENCES point_accounts (id, point_id, owner_type, owner_id)
            """,
            "ALTER TABLE point_account_defaults DROP CONSTRAINT point_account_defaults_account_fkey"

    execute """
            INSERT INTO point_account_defaults (point_id, owner_type, owner_id, account_id)
            SELECT point_id, owner_type, owner_id, id FROM point_accounts
            WHERE owner_type IN ('user', 'node')
            """,
            "DELETE FROM point_account_defaults"
  end
end
