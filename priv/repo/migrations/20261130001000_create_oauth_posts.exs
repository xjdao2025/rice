defmodule Rice.Repo.Migrations.CreateOAuthPosts do
  use Ecto.Migration

  def change do
    alter table(:oauth_authorizations) do
      add :writer_cipher, :binary
    end

    create table(:oauth_posts, primary_key: false) do
      add :id, :string, primary_key: true
      add :client_id, references(:oauth_clients, type: :text), null: false
      add :user_id, references(:users, type: :string), null: false
      add :key, :string, null: false
      add :record, :map, null: false
      add :cid, :text
    end

    create unique_index(:oauth_posts, [:client_id, :user_id, :key])
  end
end
