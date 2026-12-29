defmodule NcmClassifier.Taxation.TipiNote do
  @moduledoc """
  Uma nota da TIPI: o que determina a classificação.

  Não é comentário. A RGI 1, no próprio documento, diz que *"a classificação é
  determinada pelos textos das posições e das Notas de Seção e de Capítulo"* —
  a nota é a regra. É por isso que ela é o corpus da recuperação e o que a
  resposta cita.

  ## Os quatro tipos

      :section        nota de seção — vale para todos os capítulos da seção
      :chapter        nota de capítulo
      :subheading     nota de subposição — desce ao nível de 5 ou 6 dígitos
      :complementary  Nota Complementar da TIPI, que é brasileira e costuma
                      conceder redução de alíquota

  As três primeiras vêm do Sistema Harmonizado; a última é acréscimo nacional.

  ## O que uma nota contém

  Três coisas, e cada uma serve a recuperação de um jeito:

    * **exclusões com referência cruzada** — *"O presente Capítulo não compreende:
      b) A água do mar (posição 25.01)"*. É o que impede o erro mais comum da
      classificação, que não é não achar nada, é achar uma posição plausível.
    * **definições com limiar** — *"consideram-se 'bebidas não alcoólicas' as que
      não excedam 0,5 % vol"*. Decide entre posições vizinhas.
    * **referências a outras posições**, que dão à recuperação um grafo a seguir.

  ## A unidade é a nota, não o parágrafo

  `a) A água do mar (posição 25.01)` sozinho não significa nada — depende de
  `1.-O presente Capítulo não compreende:`. O `text` guarda a nota inteira, com
  suas alíneas, que é também a forma como um profissional a cita.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias NcmClassifier.Sources.DataLoad

  @kinds [:section, :chapter, :subheading, :complementary]

  @type t :: %__MODULE__{}

  schema "tipi_notes" do
    field :section, :string
    field :chapter, :integer
    field :kind, Ecto.Enum, values: @kinds
    field :number, :string
    field :text, :string
    field :sequence, :integer

    belongs_to :data_load, DataLoad

    timestamps(type: :utc_datetime)
  end

  @doc """
  Como o `insert_all` da ingestão não roda changeset, este caminho serve a
  teste, fixture e correção pontual.
  """
  def changeset(tipi_note \\ %__MODULE__{}, attrs) do
    tipi_note
    |> cast(attrs, [:data_load_id, :section, :chapter, :kind, :number, :text, :sequence])
    |> validate_required([:data_load_id, :kind, :number, :text, :sequence])
    |> validate_section_or_chapter()
    |> unique_constraint([:data_load_id, :kind, :section, :chapter, :number],
      name: :tipi_notes_data_load_id_kind_section_chapter_number_index
    )
    |> foreign_key_constraint(:data_load_id)
  end

  @doc """
  A citação como um profissional a escreve.

      "Capítulo 22, Nota 1"
      "Seção VI, Nota 1"
      "Capítulo 22, NC 22-1"

  Derivada, não armazenada: é apresentação, e muda sem que o dado mude.
  """
  @spec citation(t()) :: String.t()
  def citation(%__MODULE__{kind: :section} = note),
    do: "Seção #{note.section}, Nota #{note.number}"

  def citation(%__MODULE__{kind: :complementary} = note),
    do: "Capítulo #{note.chapter}, NC #{note.number}"

  def citation(%__MODULE__{kind: :subheading} = note),
    do: "Capítulo #{note.chapter}, Nota de subposição #{note.number}"

  def citation(%__MODULE__{} = note),
    do: "Capítulo #{note.chapter}, Nota #{note.number}"

  # Uma nota pertence a um capítulo ou a uma seção. Sem nenhum dos dois ela não
  # se localiza, e uma nota que não se localiza não serve para citar.
  defp validate_section_or_chapter(changeset) do
    section = get_field(changeset, :section)
    chapter = get_field(changeset, :chapter)

    if is_nil(section) and is_nil(chapter) do
      add_error(changeset, :chapter, "a note must belong to a section or a chapter")
    else
      changeset
    end
  end
end
