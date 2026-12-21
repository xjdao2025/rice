defmodule Rice.Repo.Migrations.EnableAppWallets do
  use Ecto.Migration

  def change do
    alter table(:faucet_apps) do
      add :generic, :boolean, default: false, null: false
      add :starts_at, :bigint
      add :expires_at, :bigint
      add :closed, :boolean, default: false, null: false
      add :refunded, :bigint, default: 0, null: false
      modify :amount, :bigint, null: true, from: {:bigint, null: false}
    end

    create constraint(:faucet_apps, :app_wallet_budget,
             check:
               "budget > 0 AND (generic OR amount IS NOT NULL) AND refunded >= 0 AND refunded <= budget-distributed AND (NOT closed OR (NOT active AND refunded = budget-distributed))"
           )

    create unique_index(:faucet_apps, [:digest], where: "generic")
  end
end
