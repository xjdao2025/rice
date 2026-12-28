defmodule Rice.Repo.Migrations.EventAdmission do
  use Ecto.Migration

  def up do
    alter table(:events) do
      add :auto_approve, :boolean, null: false, default: false
      add :meeting_url, :text
    end

    flush()
    execute "ALTER TABLE events ALTER COLUMN auto_approve SET DEFAULT TRUE"

    alter table(:event_applications) do
      add :checked_in_at, :utc_datetime_usec
    end
  end

  def down do
    alter table(:event_applications), do: remove(:checked_in_at)

    alter table(:events) do
      remove :auto_approve
      remove :meeting_url
    end
  end
end
