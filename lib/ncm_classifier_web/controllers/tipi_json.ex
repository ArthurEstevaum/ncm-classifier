defmodule NcmClassifierWeb.TipiJSON do
  @moduledoc """
  Serializa a alíquota de IPI de um código para a resposta pública da API.

  Fronteira entre armazenamento e contrato: os schemas podem mudar de forma sem
  que a resposta mude, e é aqui que se decide nome de campo e aninhamento.

  ## O que a resposta precisa carregar além do número

  Uma alíquota sozinha é uma afirmação sem como conferir. Três blocos a
  sustentam, e cada um responde a uma pergunta diferente:

    * `source` — **de qual edição** saiu, com a vigência e, principalmente, se
      ela foi declarada pela fonte ou inferida por nós.
    * `nomenclature` — como a **outra** fonte descreve o mesmo código. A
      descrição da TIPI atrasa em relação à da NCM, e é para isso que os ADEs
      existem; mostrar as duas deixa quem consome ver a divergência em vez de
      confiar na que escolhemos.
    * `notes` — as regras que determinam a classificação, citadas. Uma Nota
      Complementar pode reduzir a alíquota que acabamos de devolver, e por isso
      `rate` diz quando há NC no capítulo.
  """

  alias NcmClassifier.Taxation.{TipiEntry, TipiNote}
  alias NcmClassifierWeb.NcmJSON

  @doc """
  A alíquota de IPI de um código, na edição vigente para a data pedida.
  """
  def show(%{
        tipi_entry: tipi_entry,
        data_load: data_load,
        nomenclature: nomenclature,
        notes: notes,
        exceptions: exceptions
      }) do
    %{
      code: tipi_entry.code,
      description: tipi_entry.description,
      chapter: tipi_entry.chapter,
      rate: rate(tipi_entry, notes),
      source: %{
        name: data_load.source,
        url: data_load.source_url,
        declared_act: data_load.declared_act,
        valid_from: data_load.valid_from,
        valid_from_basis: data_load.valid_from_basis,
        valid_from_act: data_load.valid_from_act,
        downloaded_at: data_load.downloaded_at,
        checksum: data_load.checksum
      },
      # `nil` quando a NCM não está carregada ou não tem este código. É resposta
      # válida, não falha: a alíquota não depende da nomenclatura. O `&&` é o que
      # impede a view de desfazer a proteção que o contexto tomou.
      #
      # Reaproveita o `NcmJSON.show/1` em vez de remontar a mesma estrutura: no
      # dia em que `/ncm` ganhar um campo, este endpoint acompanha sozinho.
      nomenclature: nomenclature && NcmJSON.show(nomenclature),
      # Notas da TIPI, irmãs de `rate` — não do bloco da nomenclatura, que não as
      # publica.
      notes: Enum.map(notes, &note/1),
      # Ex-tarifários: usos específicos deste mesmo código com alíquota própria.
      # Sem eles a resposta diz "2,60%" e cala que dois usos do código são `NT`.
      exceptions: Enum.map(exceptions, &exception/1)
    }
  end

  # Três estados sobre duas colunas, e nenhum deles é zero por acidente.
  #
  # A ordem das cláusulas é a afirmação: `NT` é produto fora do campo de
  # incidência do IPI; sem alíquota própria é posição de agrupamento, cuja
  # alíquota mora nos filhos; e só o que sobra é alíquota de verdade. Invertendo
  # as duas primeiras, todo `NT` viraria `:none`.
  defp rate(%TipiEntry{} = tipi_entry, notes) do
    tipi_entry
    |> rate_kind()
    |> Map.put(:subject_to_complementary_notes, any_complementary?(notes))
  end

  defp rate_kind(%TipiEntry{not_taxed: true}), do: %{kind: :not_taxed, percent: nil}
  defp rate_kind(%TipiEntry{rate: nil}), do: %{kind: :none, percent: nil}
  defp rate_kind(%TipiEntry{rate: percent}), do: %{kind: :percent, percent: percent}

  # Uma NC concede redução de alíquota. Não afirmamos que esta foi reduzida —
  # afirmamos que existe NC no capítulo e que o número sozinho não fecha a
  # questão. É o que impede a resposta de ser um número confiante que uma norma
  # mais específica derruba.
  defp any_complementary?(notes), do: Enum.any?(notes, &(&1.kind == :complementary))

  # A citação como um profissional a escreve — é o que permite conferir a
  # afirmação contra a fonte, e já codifica seção, capítulo e número. O `kind`
  # vai junto porque separa nota de classificação de NC que mexe em alíquota.
  defp note(%TipiNote{} = tipi_note) do
    %{
      citation: TipiNote.citation(tipi_note),
      kind: tipi_note.kind
    }
  end

  # Um Ex-tarifário não tem código próprio — ele se identifica pela descrição,
  # que é como a TIPI o publica ("Ex 01 - Águas minerais naturais..."). A
  # alíquota usa os mesmos três estados, sem o aviso de NC: aquele é do capítulo
  # e já está no `rate` do topo.
  defp exception(%TipiEntry{} = tipi_entry) do
    %{
      description: tipi_entry.description,
      rate: rate_kind(tipi_entry)
    }
  end
end
