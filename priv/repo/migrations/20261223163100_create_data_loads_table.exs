defmodule NcmClassifier.Repo.Migrations.CreateDataLoadsTable do
  use Ecto.Migration

  def change do
    create table(:data_loads) do
      add :source, :string, null: false
      add :source_url, :text, null: false
      add :downloaded_at, :utc_datetime, null: false
      add :checksum, :string, null: false
      add :byte_size, :integer, null: false
      add :declared_act, :string
      add :declared_valid_on, :date
      add :completed_at, :utc_datetime
      add :record_count, :integer
      timestamps(type: :utc_datetime)
    end

    create constraint(:data_loads, :data_load_must_be_countable,
             check: "completed_at IS NULL OR record_count IS NOT NULL"
           )

    create unique_index(:data_loads, [:source, :checksum])
    create index(:data_loads, [:source, :downloaded_at], where: "completed_at IS NOT NULL")
  end
end
