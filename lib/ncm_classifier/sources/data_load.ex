defmodule NcmClassifier.Sources.DataLoad do
  use Ecto.Schema
  alias NcmClassifier.Nomenclature.NcmCode
  import Ecto.Changeset

  schema "data_loads" do
    field :source, Ecto.Enum, values: [:ncm, :tipi, :nesh]
    field :source_url, :string
    field :downloaded_at, :utc_datetime
    field :checksum, :string
    field :byte_size, :integer
    field :declared_act, :string
    field :declared_valid_on, :date
    field :completed_at, :utc_datetime
    field :record_count, :integer

    has_many :ncm_codes, NcmCode

    timestamps(type: :utc_datetime)
  end

  def init_changeset(data_load \\ %__MODULE__{}, attrs) do
    data_load
    |> cast(attrs, [
      :source,
      :source_url,
      :downloaded_at,
      :checksum,
      :byte_size,
      :declared_act,
      :declared_valid_on
    ])
    |> validate_required([:source, :source_url, :downloaded_at, :checksum, :byte_size])
    |> unique_constraint(:checksum, name: :data_loads_source_checksum_index)
  end

  def conclusion_changeset(data_load, attrs) do
    data_load
    |> cast(attrs, [:completed_at, :record_count])
    |> validate_number(:record_count, greater_than_or_equal_to: 0)
    |> validate_required([:completed_at, :record_count])
  end
end
