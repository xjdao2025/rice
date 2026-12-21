defmodule Rice.Repo.Migrations.CreateFaucetApps do
  use Ecto.Migration
  import Rice.Migration

  def change do
    create table(:faucet_apps, primary_key: false) do
      tsid_primary_key()
      add :owner_id, tsid_references(:users), null: false
      add :point_id, tsid_references(:points), null: false
      add :wallet_id, tsid_references(:point_accounts), null: false
      add :name, :string, null: false
      add :digest, :binary, null: false
      add :budget, :bigint, null: false
      add :amount, :bigint, null: false
      add :distributed, :bigint, default: 0, null: false
      add :active, :boolean, default: true, null: false
    end

    create unique_index(:faucet_apps, [:wallet_id])
    create unique_index(:faucet_apps, [:owner_id, :point_id, :name])

    create constraint(:faucet_apps, :valid_faucet_budget,
             check: "amount > 0 AND budget >= amount AND distributed BETWEEN 0 AND budget"
           )

    create table(:faucet_claims, primary_key: false) do
      add :app_id, tsid_references(:faucet_apps), primary_key: true
      add :user_id, tsid_references(:users), primary_key: true
      add :transaction_id, tsid_references(:point_transactions), null: false
    end
  end
end
