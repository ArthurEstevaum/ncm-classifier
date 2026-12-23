defmodule NcmClassifier.Repo.Migrations.CreateNcmCodesTable do
  use Ecto.Migration

  def change do
    create table(:ncm_codes) do
      add :data_load_id, references(:data_loads, on_delete: :delete_all), null: false
      add :code, :string, null: false
      add :description, :text, null: false
      add :valid_period, :daterange, null: false
      add :act_type, :string
      add :act_number, :integer
      add :act_year, :integer
      add :payload, :map, null: false

      timestamps(type: :utc_datetime)
    end

    create constraint(:ncm_codes, :no_overlapping_validity_per_code,
             exclude: "gist (data_load_id WITH =, code WITH=, valid_period WITH &&)"
           )

    create constraint(:ncm_codes, :valid_period_must_not_be_empty,
             check: "NOT isempty(valid_period)"
           )

    create index(:ncm_codes, [:data_load_id, :code])
  end
end
