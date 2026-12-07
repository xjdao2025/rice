defmodule Rice.Repo.Migrations.CreateOauthProvider do
  use Ecto.Migration

  def change do
    create table(:oauth_clients, primary_key: false) do
      add :id, :text, primary_key: true
      add :secret_hash, :binary, null: false
      add :name, :text, null: false
      add :redirect_uri, :text, null: false
      add :scopes, {:array, :text}, null: false
      add :active, :boolean, default: true, null: false
    end

    create table(:oauth_authorizations, primary_key: false) do
      add :id, :binary, primary_key: true
      add :request_hash, :binary, null: false
      add :client_id, references(:oauth_clients, type: :text), null: false
      add :user_id, references(:users, type: :string, on_delete: :delete_all), null: false
      add :scope, :text, null: false
      add :redirect_uri, :text, null: false
      add :challenge, :text, null: false
      add :state, :text, null: false
      add :stage, :text, null: false
      add :expires, :bigint, null: false
    end

    create unique_index(:oauth_authorizations, [:request_hash])
    create index(:oauth_authorizations, [:expires])
  end
end
