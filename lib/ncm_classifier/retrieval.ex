defmodule NcmClassifier.Retrieval do
  @moduledoc """
  Monta o corpus recuperável de uma carga.

  ## Por que é um segundo passo

  A ingestão é atômica e tem de ser rápida: ou a carga inteira entra, ou nenhuma
  linha entra. Montar caminho para 15 mil códigos — e, mais tarde, calcular
  embedding para cada um — não cabe nessa transação. Então a indexação é um passo
  próprio, com a sua própria transação, e a `data_loads` ganhou um `indexed_at`
  ao lado do `completed_at` para que a diferença entre "entrou" e "dá para
  buscar" seja um fato no banco em vez de suposição.

  ## O que vira chunk

  Duas fontes, duas formas, um corpus:

    * **código NCM** — o caminho inteiro dos ancestrais, porque a descrição
      publicada não se sustenta sozinha (veja
      `NcmClassifier.Nomenclature.CodePath`)
    * **nota da TIPI** — a nota com suas alíneas, que já é a unidade certa, e
      cuja citação já existe em `TipiNote.citation/1`

  Os dois moram na mesma tabela de propósito: a recuperação precisa ranqueá-los
  juntos, porque é a nota que decide entre dois códigos plausíveis.
  """

  import Ecto.Query

  alias NcmClassifier.Nomenclature.{CodePath, NcmCode}
  alias NcmClassifier.Repo
  alias NcmClassifier.Retrieval.{Chunk, Folding}
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Taxation.TipiNote

  @typedoc """
  Um resultado de busca. `code` é nulo quando o chunk é uma nota — nota não
  classifica nada sozinha, ela decide entre códigos.
  """
  @type result :: %{
          citation: String.t(),
          code: String.t() | nil,
          chapter: integer() | nil,
          content: String.t(),
          score: float()
        }

  @doc """
  Busca no corpus indexado.

  Três estratégias, e a razão de haver três é **medida**, não gosto:

    * `:fts` — `tsvector` em português com dobra de acento. Acha termo técnico
      literal. Não acha plural irregular: Snowball manda `minerais` para `miner`
      e deixa `mineral` como está, então "água mineral" não acha "Águas
      minerais".
    * `:trigram` — `word_similarity` sobre o texto dobrado. Cobre exatamente essa
      variação morfológica, e também erro de digitação. Em compensação não sabe
      nada de significado: "cafezinho em cápsula" contra "café torrado" dá 0,27.
    * `:hybrid` — funde as duas por **RRF**, que soma `1/(k + posição)` de cada
      ranqueamento. Funde por posição e não por score porque `ts_rank` e
      `word_similarity` não vivem na mesma escala — somá-los diretamente deixaria
      o de maior amplitude decidir sozinho.

  Busca nas edições **indexadas** de cada fonte, não nas mais recentes: carga
  ingerida e ainda não indexada não tem conteúdo, e responder pela anterior sem
  dizer traria de volta o problema da edição errada.

  ## O desempate não é detalhe

  `ts_rank` empata muito neste corpus: numa consulta medida, 4 chunks dividiam a
  primeira pontuação, 6 a segunda, 19 a terceira e 82 a quarta. Sem critério de
  desempate o Postgres devolve quem quiser — e muda conforme o `LIMIT`, porque o
  planejador troca de estratégia de ordenação. Medindo a mesma coisa com limites
  5, 10 e 20, o número de acertos em primeiro lugar deu 8, 10 e 7.

  O desempate é em três níveis:

    1. **código mais longo primeiro** — entre dois chunks igualmente pontuados, o
       de nível mais profundo é o mais específico, e especificidade é o que a
       tarefa pede. Quem pergunta por um produto quer o item de 8 dígitos, não a
       posição de 4 que o contém.
    2. **`nulls last`** porque nota não tem código. Sem isso o `DESC` do Postgres
       traria os nulos primeiro e toda nota subiria ao topo de cada bloco de
       empate — competindo com códigos numa disputa que não é dela.
    3. **`id`** para fechar: arbitrário, mas garante reprodutibilidade, e sem
       reprodutibilidade a métrica não significa nada.
  """
  @spec search(String.t(), keyword()) :: [result()]
  def search(query, opts \\ []) when is_binary(query) do
    limit = Keyword.get(opts, :limit, 10)
    strategy = Keyword.get(opts, :strategy, :fts)
    load_ids = Keyword.get_lazy(opts, :data_load_ids, &indexed_load_ids/0)

    case strategy do
      :fts -> fts_search(query, load_ids, limit)
      :trigram -> trigram_search(query, load_ids, limit)
      :hybrid -> hybrid_search(query, load_ids, limit)
    end
  end

  defp fts_search(query, load_ids, limit) do
    case or_query(query) do
      "" ->
        []

      terms ->
        Repo.all(
          from c in Chunk,
            left_join: n in assoc(c, :ncm_code),
            where: c.data_load_id in ^load_ids,
            # `content_tsv` entra por `fragment` porque não está no schema, e não
            # está no schema de propósito: é coluna gerada, e a ausência de um
            # caminho de escrita é o que garante que ela e `content` nunca
            # discordem.
            where: fragment("content_tsv @@ to_tsquery('portuguese_unaccent', ?)", ^terms),
            order_by: [
              desc: selected_as(:score),
              desc_nulls_last: fragment("length(?)", n.code),
              asc: c.id
            ],
            limit: ^limit,
            select: %{
              citation: c.citation,
              code: n.code,
              chapter: c.chapter,
              content: c.content,
              score:
                selected_as(
                  fragment("ts_rank(content_tsv, to_tsquery('portuguese_unaccent', ?))", ^terms),
                  :score
                )
            }
        )
    end
  end

  @doc """
  Os termos da consulta ligados por **OU**, para o `to_tsquery`.

  `plainto_tsquery` liga por **E**, e isso é um filtro, não um ranqueamento: basta
  uma palavra que a nomenclatura não usa para o resultado ser zero. Foi o que a
  primeira medição mostrou — `"forno de micro-ondas"` achava `8516.50.00`, e
  `"forno de micro-ondas para cozinha"` não achava **nada**, porque nenhum chunk
  contém "cozinha".

  Descrição de produto de gente sempre tem palavra que a tabela não tem. Com OU, a
  palavra sobrando deixa de eliminar e passa a só não somar: o `ts_rank` ordena
  por quantas casaram e com que peso.

  A radicalização continua no Postgres, com a mesma configuração do índice —
  replicar Snowball em Elixir seria garantir que os dois lados divergissem.
  Daqui sai só a tokenização, e palavra vazia o próprio `to_tsquery` descarta.
  """
  @spec or_query(String.t()) :: String.t()
  def or_query(query) do
    query
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
    |> Enum.join(" | ")
  end

  defp trigram_search(query, load_ids, limit) do
    # Os dois lados passam pela mesma dobra. Dobrar só um é o bug que não dá erro.
    folded = Folding.fold(query)

    Repo.all(
      from c in Chunk,
        left_join: n in assoc(c, :ncm_code),
        where: c.data_load_id in ^load_ids,
        # `<%` e não `%`: `similarity` compara as strings inteiras, e 291
        # caracteres de caminho contra 12 de consulta dá semelhança perto de zero.
        # `word_similarity` compara a consulta contra as palavras de dentro.
        where: fragment("? <% ?", ^folded, c.content_folded),
        order_by: [
          desc: selected_as(:score),
          desc_nulls_last: fragment("length(?)", n.code),
          asc: c.id
        ],
        limit: ^limit,
        select: %{
          citation: c.citation,
          code: n.code,
          chapter: c.chapter,
          content: c.content,
          score: selected_as(fragment("word_similarity(?, ?)", ^folded, c.content_folded), :score)
        }
    )
  end

  # Cada perna traz mais candidatos do que o resultado final: fundir duas listas
  # já cortadas no limite descartaria justamente o item que uma delas colocou em
  # décimo e a outra em primeiro.
  @rrf_k 60
  @rrf_overfetch 3

  defp hybrid_search(query, load_ids, limit) do
    candidates = limit * @rrf_overfetch

    [
      fts_search(query, load_ids, candidates),
      trigram_search(query, load_ids, candidates)
    ]
    |> fuse()
    |> Enum.take(limit)
  end

  @doc """
  Reciprocal Rank Fusion: soma `1/(k + posição)` de cada ranqueamento.

  `k` amortece as primeiras posições — sem ele, o primeiro lugar de um
  ranqueamento valeria o dobro do segundo, e uma perna confiante passaria por
  cima do consenso das outras. 60 é o valor da literatura, e é o padrão aqui
  porque não temos medição que justifique outro.

  Pública e pura para que a fusão seja testável sem banco, e para que a terceira
  perna — embedding — entre sem mexer nela.
  """
  @spec fuse([[result()]], pos_integer()) :: [result()]
  def fuse(rankings, k \\ @rrf_k) do
    rankings
    |> Enum.flat_map(&Enum.with_index(&1, 1))
    |> Enum.group_by(fn {result, _position} -> result.citation end)
    |> Enum.map(fn {_citation, entries} ->
      score =
        Enum.reduce(entries, 0.0, fn {_result, position}, acc -> acc + 1 / (k + position) end)

      {result, _position} = hd(entries)
      %{result | score: score}
    end)
    |> Enum.sort_by(&{-&1.score, &1.citation})
  end

  @doc """
  A edição **buscável** mais recente de uma fonte.

  Irmã do `Taxation.load_for/2`, com outra condição: lá o critério é vigência,
  aqui é ter conteúdo indexado. A busca não tem data de referência — ela recupera
  do que existe hoje, e a resposta cita de qual edição veio.
  """
  @spec current_index(atom()) :: {:ok, DataLoad.t()} | {:error, :no_index}
  def current_index(source) do
    query =
      from d in DataLoad,
        where: d.source == ^source and not is_nil(d.indexed_at),
        order_by: [desc: d.indexed_at, desc: d.downloaded_at],
        limit: 1

    case Repo.one(query) do
      nil -> {:error, :no_index}
      data_load -> {:ok, data_load}
    end
  end

  defp indexed_load_ids do
    Repo.all(
      from d in DataLoad,
        where: not is_nil(d.indexed_at),
        distinct: [d.source],
        order_by: [asc: d.source, desc: d.indexed_at, desc: d.downloaded_at],
        select: d.id
    )
  end

  @doc """
  Monta os chunks de uma carga e a carimba como buscável.

  A leitura e a montagem acontecem **fora** da transação — não há razão para
  segurar uma conexão enquanto 15 mil caminhos são concatenados, e uma carga
  incompleta deve ser recusada sem nunca ter aberto transação. A escrita e o
  carimbo acontecem dentro, juntos: carga carimbada sem chunk seria uma edição
  que a busca considera e que não tem conteúdo.
  """
  @spec index_load(DataLoad.t()) :: {:ok, DataLoad.t()} | {:error, term()}
  def index_load(%DataLoad{completed_at: nil}), do: {:error, :load_not_completed}

  def index_load(%DataLoad{indexed_at: %DateTime{}} = data_load),
    do: {:ok, data_load}

  def index_load(%DataLoad{source: :ncm} = data_load),
    do: write_chunks(data_load, ncm_chunks(data_load))

  def index_load(%DataLoad{source: :tipi} = data_load),
    do: write_chunks(data_load, tipi_chunks(data_load))

  def index_load(%DataLoad{source: source}), do: {:error, {:source_not_indexable, source}}

  # Um caminho por código, montado a partir do mapa inteiro da edição — o
  # ancestral de um código é o maior prefixo dele que existe **nesta** carga.
  #
  # A forma pontuada vem do `payload`, extraída no próprio Postgres: trazer os
  # 3 MB de JSON para o Elixir só para ler um campo seria desperdício. Se faltar,
  # a citação cai no código sem pontos, que ainda identifica a linha.
  defp ncm_chunks(%DataLoad{} = data_load) do
    rows =
      Repo.all(
        from c in NcmCode,
          where: c.data_load_id == ^data_load.id,
          select: {c.id, c.code, c.description, fragment("? ->> 'Codigo'", c.payload)}
      )

    descriptions =
      Map.new(rows, fn {_id, code, description, _formatted} -> {code, description} end)

    paths = CodePath.paths(descriptions)

    Enum.map(rows, fn {id, code, _description, formatted} ->
      %{
        ncm_code_id: id,
        tipi_note_id: nil,
        citation: "NCM #{formatted || code}",
        content: Map.fetch!(paths, code),
        chapter: chapter_of(code)
      }
    end)
  end

  # A nota já é a unidade e a citação já existe. O texto entra como está: é prosa
  # da própria norma, sem marcação a limpar.
  defp tipi_chunks(%DataLoad{} = data_load) do
    from(n in TipiNote, where: n.data_load_id == ^data_load.id, order_by: n.sequence)
    |> Repo.all()
    |> Enum.map(fn note ->
      %{
        ncm_code_id: nil,
        tipi_note_id: note.id,
        citation: TipiNote.citation(note),
        content: note.text,
        chapter: note.chapter
      }
    end)
  end

  defp write_chunks(%DataLoad{} = data_load, chunks) do
    Repo.transact(fn ->
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      chunks
      |> Enum.map(&complete_row(&1, data_load.id, now))
      # Sete colunas por linha contra o teto de 65.535 parâmetros por declaração
      # do Postgres: acima de 9.362 linhas o `insert_all` falharia. Mil é folga
      # com sobra e mantém cada declaração pequena.
      |> Enum.chunk_every(1000)
      |> Enum.each(fn batch -> Repo.insert_all(Chunk, batch) end)

      Repo.update(DataLoad.index_changeset(data_load, %{indexed_at: now}))
    end)
  end

  # `content_folded` sai de `content` aqui, no mesmo lugar em que a linha se
  # completa: não há caminho que grave uma sem a outra.
  defp complete_row(chunk, data_load_id, now) do
    chunk
    |> Map.put(:data_load_id, data_load_id)
    |> Map.put(:content_folded, Folding.fold(chunk.content))
    |> Map.put(:inserted_at, now)
    |> Map.put(:updated_at, now)
  end

  defp chapter_of(code) when byte_size(code) >= 2,
    do: code |> binary_part(0, 2) |> String.to_integer()

  defp chapter_of(_code), do: nil
end
