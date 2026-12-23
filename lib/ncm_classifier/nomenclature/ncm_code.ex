defmodule NcmClassifier.Nomenclature.NcmCode do
  alias NcmClassifier.DateRange
  alias NcmClassifier.Sources.DataLoad
  use Ecto.Schema
  import Ecto.Changeset

  schema "ncm_codes" do
    field :code, :string
    field :description, :string
    field :valid_period, DateRange
    field :act_type, :string
    field :act_number, :integer
    field :act_year, :integer
    field :payload, :map

    belongs_to :data_load, DataLoad

    timestamps(type: :utc_datetime)
  end

  def changeset(ncm_code \\ %__MODULE__{}, attrs) do
    ncm_code
    |> cast(attrs, [
      :data_load_id,
      :code,
      :description,
      :valid_period,
      :act_type,
      :act_number,
      :act_year,
      :payload
    ])
    |> validate_required([:data_load_id, :code, :description, :valid_period, :payload])
    |> exclusion_constraint(:valid_period, name: :no_overlapping_validity_per_code)
    |> foreign_key_constraint(:data_load_id)
  end
end
