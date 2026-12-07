defmodule Rice.Repo.Migrations.AddOauthClientOwner do
  use Ecto.Migration

  def change do
    alter table(:oauth_clients) do
      add :owner_id, references(:users, type: :string, on_delete: :restrict)
    end

    create index(:oauth_clients, [:owner_id])
  end
end
