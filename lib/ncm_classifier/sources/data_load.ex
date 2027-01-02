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
    field :amending_acts, {:array, :string}

    # Quando esta edição passou a valer, e como sabemos disso. Separado de
    # `declared_valid_on` porque são coisas diferentes: aquele é o que a fonte
    # afirmou, este é o que nós concluímos. A NCM declara; a TIPI não declara
    # nada e a data sai do máximo entre os atos de alteração anotados no corpo
    # do arquivo. Guardar a base junto evita que a resposta tenha de deduzi-la
    # ramificando por fonte.
    field :valid_from, :date
    field :valid_from_basis, Ecto.Enum, values: [:declared, :inferred]
    field :valid_from_act, :string

    field :completed_at, :utc_datetime
    field :record_count, :integer
    field :indexed_at, :utc_datetime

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
      :declared_valid_on,
      :amending_acts,
      :valid_from,
      :valid_from_basis,
      :valid_from_act
    ])
    |> validate_required([:source, :source_url, :downloaded_at, :checksum, :byte_size])
    |> unique_constraint(:checksum, name: :data_loads_source_checksum_index)
    |> check_constraint(:valid_from,
      name: :valid_from_and_basis_travel_together,
      message: "a date and its basis must be given together"
    )
  end

  @doc """
  Carimba a carga como **buscável**, que é estado diferente de ingerida.

  Entre uma coisa e outra existe uma janela: os dados entraram inteiros e ainda
  não há chunk nenhum. A busca não pode responder por essa carga, e responder pela
  anterior sem dizer traria de volta o problema da edição errada por outra porta.
  """
  def index_changeset(data_load, attrs) do
    data_load
    |> cast(attrs, [:indexed_at])
    |> validate_required([:indexed_at])
    |> check_constraint(:indexed_at,
      name: :indexed_load_is_complete,
      message: "an incomplete load cannot be indexed"
    )
  end

  def conclusion_changeset(data_load, attrs) do
    data_load
    |> cast(attrs, [:completed_at, :record_count])
    |> validate_number(:record_count, greater_than_or_equal_to: 0)
    |> validate_required([:completed_at, :record_count])
  end
end
