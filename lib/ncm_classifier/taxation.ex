defmodule NcmClassifier.Taxation do
  @moduledoc """
  Responde qual é a alíquota de IPI de um código numa data.

  A TIPI não declara vigência. O que o arquivo entrega é um conjunto de atos de
  alteração anotados no corpo, e o `valid_from` da carga é **inferido** do mais
  recente deles — veja `NcmClassifier.Sources.TipiParser.parse_header/1`.

  Isso obriga a distinguir duas datas que podem ser confundidas:

      downloaded_at   quando o sistema soube
      valid_from      quando a norma passou a valer

  Ordenar edições por `downloaded_at` responde "a última que baixamos", que não
  é a pergunta. Uma edição antiga reingerida de um arquivo guardado tem
  `downloaded_at` novo e `valid_from` velho; quem ordena pelo primeiro responde a
  partir de uma tabela revogada, com a cara de quem sabe. Por isso a ordenação é
  `valid_from` primeiro, e `downloaded_at` só desempata entre duas cargas da
  mesma edição.

  ## Não saber é uma resposta

  Os desfechos de ausência são quatro, e nenhum deles pode virar os outros:

      :no_data_loaded              não há carga nenhuma desta fonte
      {:no_edition_for, date}      há cargas, nenhuma cobre essa data
      {:chapter_not_ingested, n}   o capítulo está fora do recorte ingerido
      :not_found                   o capítulo está carregado e o código não está nele

  Colapsar `{:chapter_not_ingested, 84}` em `:not_found` faria o serviço afirmar
  "este código não tem IPI" quando a verdade é "não sei". É a diferença entre
  silêncio e erro — e um 404 sobre um capítulo que nunca carregamos é erro.
  """

  import Ecto.Query

  alias NcmClassifier.Nomenclature.NcmCodeNormalizer
  alias NcmClassifier.Repo
  alias NcmClassifier.Sources
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Taxation.{TipiEntry, TipiNote}

  @type result :: %{
          tipi_entry: TipiEntry.t(),
          data_load: DataLoad.t(),
          nomenclature: %{ncm_code: term(), data_load: DataLoad.t()} | nil,
          notes: [TipiNote.t()],
          exceptions: [TipiEntry.t()]
        }

  @doc """
  A alíquota de IPI do código, na edição vigente para a data.

  `nomenclature`, `notes` e `exceptions` são **enriquecimento**: entram depois do
  `with`, no corpo do sucesso, porque nenhum dos três pode derrubar a resposta. A
  alíquota não depende deles.
  """
  @spec rate_for(String.t(), Date.t()) :: {:ok, result()} | {:error, term()}
  def rate_for(code, %Date{} = date) do
    with {:ok, normalized_code} <- NcmCodeNormalizer.normalize_code(code),
         {:ok, data_load} <- load_for(:tipi, date),
         {:ok, tipi_entry} <- fetch_entry(data_load, normalized_code) do
      {:ok,
       %{
         tipi_entry: tipi_entry,
         data_load: data_load,
         nomenclature: nomenclature(normalized_code, date),
         notes: notes_for_chapter(data_load, tipi_entry.chapter),
         exceptions: exceptions_for(data_load, normalized_code)
       }}
    end
  end

  @doc """
  A edição da fonte que vigorava na data: a de maior `valid_from` que não a
  ultrapassa.

  Não há `valid_until` em lugar nenhum — só se sabe que uma edição terminou
  quando a próxima chega, e gravar isso obrigaria a reescrever a linha anterior
  a cada carga. O intervalo se deriva aqui.

  Cargas sem `valid_from` nunca casam, porque `NULL <= $1` é `NULL`. É o caso da
  NCM, onde a vigência é por linha e não por carga.
  """
  @spec load_for(atom(), Date.t()) ::
          {:ok, DataLoad.t()} | {:error, :no_data_loaded | {:no_edition_for, Date.t()}}
  def load_for(source, %Date{} = date) do
    query =
      from d in DataLoad,
        where: d.source == ^source and not is_nil(d.completed_at) and d.valid_from <= ^date,
        order_by: [desc: d.valid_from, desc: d.downloaded_at],
        limit: 1

    case Repo.one(query) do
      nil -> no_edition(source, date)
      data_load -> {:ok, data_load}
    end
  end

  # Só no ramo da ausência, e por um bit: ter carga desta fonte e não ter edição
  # para a data são duas verdades diferentes. A primeira é "estou sem dado", a
  # segunda é "não cubro essa época" — e responder 503 para a segunda mandaria o
  # consumidor tentar de novo mais tarde para sempre.
  #
  # A sonda repete as condições da consulta principal **menos** o limite de data,
  # `valid_from` inclusive: uma carga sem vigência não responde por data nenhuma,
  # então contá-la aqui faria toda data receber `{:no_edition_for, _}` e o
  # consumidor tentaria outras datas para sempre. Sem edição datável, a verdade é
  # que não há dado.
  defp no_edition(source, date) do
    exists? =
      Repo.exists?(
        from d in DataLoad,
          where: d.source == ^source and not is_nil(d.completed_at) and not is_nil(d.valid_from)
      )

    if exists?, do: {:error, {:no_edition_for, date}}, else: {:error, :no_data_loaded}
  end

  # Sem `distinct` nem `limit`: o `where` é sobre `(data_load_id, code)`, que tem
  # índice único. Se um dia houvesse duplicata, é melhor o `Repo.one` estourar do
  # que uma delas ser escolhida em silêncio.
  defp fetch_entry(%DataLoad{} = data_load, code) do
    query =
      from t in TipiEntry,
        where: t.data_load_id == ^data_load.id and t.code == ^code

    case Repo.one(query) do
      nil -> absent(data_load, code)
      tipi_entry -> {:ok, tipi_entry}
    end
  end

  # Só dá para dizer "não existe" sobre um capítulo que foi carregado. A pergunta
  # é feita ao dado, não ao recorte pretendido: a constante diz o que quisemos
  # ingerir, a consulta diz o que esta edição realmente contém — e sobrevive a um
  # capítulo que veio pela metade.
  defp absent(%DataLoad{} = data_load, code) when byte_size(code) >= 2 do
    chapter = code |> binary_part(0, 2) |> String.to_integer()

    ingested? =
      Repo.exists?(
        from t in TipiEntry,
          where: t.data_load_id == ^data_load.id and t.chapter == ^chapter
      )

    if ingested?, do: {:error, :not_found}, else: {:error, {:chapter_not_ingested, chapter}}
  end

  # Menos de dois dígitos não nomeia capítulo nenhum, e não existe NCM de um
  # dígito — os níveis são 2, 4, 5, 6, 7 e 8.
  defp absent(_data_load, code), do: {:error, {:invalid_code, code}}

  # A TIPI carrega a própria descrição, e ela atrasa em relação à NCM — os ADEs
  # existem para ressincronizar as duas. Devolver as duas deixa quem consome
  # *ver* a divergência em vez de confiar na que escolhemos.
  #
  # Engolir o erro é quase sempre errado; aqui é correto, porque a ausência do
  # bloco é uma resposta válida e a alíquota não depende dele. O `get_ncm_code/2`
  # já resolve os dois eixos sozinho: edição mais recente da NCM, linha filtrada
  # por `valid_period @> data`.
  defp nomenclature(code, date) do
    case Sources.get_ncm_code(code, date) do
      {:ok, found} -> found
      {:error, _reason} -> nil
    end
  end

  @doc """
  As notas que governam um capítulo, na ordem do documento.

  Não existe nota "do código": nota pende de capítulo ou de seção, e é ela que
  determina a classificação — uma NC pode inclusive reduzir a alíquota que a
  consulta acabou de devolver.

  Pública porque dois caminhos precisam dela: a alíquota, para avisar que existe
  NC no capítulo, e a busca, para justificar um candidato. E é **consulta por
  capítulo**, não recuperação por similaridade: a nota nunca nomeia o produto, e
  esperar que ela vença um ranqueamento sobre descrição de produto é o motivo de
  `note_recall` ter dado zero.

  O `select` traz só o que a citação precisa. Sem ele viria o `text` de cada nota,
  parágrafos inteiros, para a resposta descartar.

  Filtrar por `chapter` deixa de fora as notas de seção, que têm `chapter` nulo:
  `tipi_entries` não guarda `section`, então o mapeamento capítulo→seção continua
  pendente.
  """
  @spec notes_for_chapter(DataLoad.t(), integer() | [integer()]) :: [TipiNote.t()]
  def notes_for_chapter(%DataLoad{} = data_load, chapter) when is_integer(chapter) do
    notes_for_chapter(data_load, [chapter])
  end

  def notes_for_chapter(%DataLoad{} = data_load, chapters) when is_list(chapters) do
    Repo.all(
      from n in TipiNote,
        where: n.data_load_id == ^data_load.id and n.chapter in ^chapters,
        order_by: [asc: n.chapter, asc: n.sequence],
        select: [:kind, :section, :chapter, :number]
    )
  end

  # Os Ex-tarifários do código: usos específicos dele com alíquota própria.
  #
  # `22011000` é tributado a 2,60%, e dois Ex-tarifários dele são `NT`. Devolver
  # só os 2,60% é o mesmo defeito das Notas Complementares em outra roupa — um
  # número confiante que uma norma mais específica derruba. Nesta edição são 96
  # códigos com Ex-tarifário.
  #
  # São as linhas de continuação: `code` nulo e `parent_code` apontando para
  # este código. O `rate_for/2` nunca as alcança pela busca, porque busca por
  # `code` — então elas só aparecem aqui.
  defp exceptions_for(%DataLoad{} = data_load, code) do
    Repo.all(
      from t in TipiEntry,
        where: t.data_load_id == ^data_load.id and t.parent_code == ^code,
        order_by: t.sequence,
        select: [:description, :rate, :not_taxed]
    )
  end
end
