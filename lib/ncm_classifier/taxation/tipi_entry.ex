defmodule NcmClassifier.Taxation.TipiEntry do
  @moduledoc """
  Uma linha da TIPI como publicada, dentro de uma edição.

  Guarda mais que alíquota: a tabela traz hierarquia (posições de 4 dígitos, que
  são cabeçalho e não têm alíquota) e Ex-tarifários (que têm alíquota própria e
  se penduram no código anterior). Daí o nome ser `entry` e não `rate`.

  ## Sem vigência por linha

  Diferente de `NcmClassifier.Nomenclature.NcmCode`, aqui **não há
  `valid_period`**: o DOCX da TIPI não traz data alguma por linha. O arquivo
  inteiro é uma edição, e a vigência é propriedade da edição.

  A data da consulta serve para
  escolher **a edição**, e dentro dela a alíquota é o que é. Inventar datas por
  linha fingiria uma precisão que a fonte não dá.

  ## Os três estados da alíquota

      rate: 3.25,  not_taxed: false   ->  incide 3,25%
      rate: 0,     not_taxed: false   ->  incide, alíquota nula
      rate: nil,   not_taxed: true    ->  fora do campo de incidência (NT)
      rate: nil,   not_taxed: false   ->  linha sem alíquota (posição, cabeçalho)

  O quarto arranjo — `not_taxed` com alíquota — é recusado pelo banco.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias NcmClassifier.Sources.DataLoad

  @type t :: %__MODULE__{}

  schema "tipi_entries" do
    field :chapter, :integer
    field :code, :string
    field :parent_code, :string
    field :description, :string
    field :rate, :decimal
    field :not_taxed, :boolean, default: false
    field :sequence, :integer

    belongs_to :data_load, DataLoad

    timestamps(type: :utc_datetime)
  end

  @doc """
  Um lançamento da TIPI.

  Como a ingestão escreve em lote por `Repo.insert_all/3`, que não roda
  changeset, este caminho serve a teste, fixture e correção pontual — e é o
  único lugar onde a violação da check constraint vira erro de validação em vez
  de exceção.
  """
  def changeset(tipi_entry \\ %__MODULE__{}, attrs) do
    tipi_entry
    |> cast(attrs, [
      :data_load_id,
      :chapter,
      :code,
      :parent_code,
      :description,
      :rate,
      :not_taxed,
      :sequence
    ])
    |> validate_required([:data_load_id, :chapter, :description, :sequence])
    |> validate_number(:rate, greater_than_or_equal_to: 0)
    |> check_constraint(:not_taxed, name: :not_taxed_has_no_rate)
    |> unique_constraint([:data_load_id, :code], name: :tipi_entries_data_load_id_code_index)
    |> foreign_key_constraint(:data_load_id)
  end
end
