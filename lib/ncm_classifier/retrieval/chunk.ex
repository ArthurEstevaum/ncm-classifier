defmodule NcmClassifier.Retrieval.Chunk do
  @moduledoc """
  Uma unidade recuperável, com a citação que a identifica.

  O chunk não é um recorte de N tokens: é a **unidade citável** da fonte. Um
  código NCM com o caminho inteiro dos ancestrais, ou uma nota da TIPI com suas
  alíneas. Recortar por tamanho destruiria justamente a citação, que é o que a
  resposta precisa devolver.

  ## Sem coluna `kind`

  A fonte é derivável de qual referência está preenchida, e dado derivável que
  pode divergir da derivação é passivo. Filtrar por fonte é
  `where: not is_nil(c.ncm_code_id)`, que os índices parciais cobrem.

  ## A referência é composta

  As chaves estrangeiras incluem `data_load_id`, então o banco recusa um chunk de
  uma edição apontando para a linha de outra. Não é checagem: é estado
  irrepresentável.

  ## `content_tsv` não está aqui

  É coluna gerada pelo Postgres a partir de `content`, com a configuração
  `portuguese_unaccent`. Declará-la no schema convidaria a aplicação a escrevê-la
  — e é a ausência desse caminho que garante que `content` e `content_tsv` nunca
  discordem.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias NcmClassifier.Nomenclature.NcmCode
  alias NcmClassifier.Retrieval.Folding
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Taxation.TipiNote

  @type t :: %__MODULE__{}

  schema "chunks" do
    field :citation, :string
    field :content, :string

    # Derivada de `content`, nunca recebida de fora — veja `put_folded/1`.
    field :content_folded, :string

    field :chapter, :integer

    belongs_to :data_load, DataLoad
    belongs_to :ncm_code, NcmCode
    belongs_to :tipi_note, TipiNote

    timestamps(type: :utc_datetime)
  end

  @doc """
  A indexação escreve com `insert_all` e não passa por aqui. Este caminho serve a
  teste, fixture e correção pontual — e é onde as constraints do banco viram erro
  de changeset em vez de exceção.
  """
  def changeset(chunk \\ %__MODULE__{}, attrs) do
    chunk
    |> cast(attrs, [:data_load_id, :ncm_code_id, :tipi_note_id, :citation, :content, :chapter])
    |> validate_required([:data_load_id, :citation, :content])
    |> put_folded()
    |> validate_exactly_one_reference()
    |> check_constraint(:content,
      name: :content_is_not_blank,
      message: "can't be blank"
    )
    |> check_constraint(:ncm_code_id,
      name: :chunk_refers_to_exactly_one_row,
      message: "a chunk must refer to exactly one row"
    )
    |> unique_constraint(:ncm_code_id)
    |> unique_constraint(:tipi_note_id)
    |> foreign_key_constraint(:data_load_id)
    |> foreign_key_constraint(:ncm_code_id)
    |> foreign_key_constraint(:tipi_note_id)
  end

  # `content_folded` não está no `cast`: ela é derivada aqui e na indexação, pelo
  # mesmo `Folding.fold/1`. Aceitá-la de fora abriria caminho para uma linha com
  # `content` e `content_folded` discordando — e é exatamente a discordância entre
  # o texto indexado e o texto buscado que não dá erro nenhum.
  defp put_folded(changeset) do
    case get_change(changeset, :content) do
      nil -> changeset
      content -> put_change(changeset, :content_folded, Folding.fold(content))
    end
  end

  # Espelha a check do banco no changeset, para que o caso comum vire erro de
  # campo em vez de violar constraint e abortar a transação.
  defp validate_exactly_one_reference(changeset) do
    refs = [get_field(changeset, :ncm_code_id), get_field(changeset, :tipi_note_id)]

    case Enum.count(refs, &(not is_nil(&1))) do
      1 -> changeset
      _ -> add_error(changeset, :ncm_code_id, "a chunk must refer to exactly one row")
    end
  end
end
