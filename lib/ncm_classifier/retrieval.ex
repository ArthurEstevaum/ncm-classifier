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
  alias NcmClassifier.Taxation
  alias NcmClassifier.Taxation.TipiNote

  # As fontes que têm estratégia de indexação. Usado tanto pelo despacho de
  # `index_load/1` quanto pela varredura, que precisa não tropeçar numa carga de
  # fonte que ainda não sabemos indexar.
  @indexable [:ncm, :tipi]

  @typedoc """
  Um resultado de busca. `code` é nulo quando o chunk é uma nota — nota não
  classifica nada sozinha, ela decide entre códigos.
  """
  @type result :: %{
          citation: String.t(),
          code: String.t() | nil,
          code_formatted: String.t() | nil,
          description: String.t() | nil,
          chapter: integer() | nil,
          content: String.t(),
          score: float(),
          matched_by: [:fts | :trigram]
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
    * `:fallback` — FTS, e trigrama **só quando a FTS volta vazia**. Trata o
      trigrama como rede de segurança em vez de co-ranqueador. **É o padrão**:
      iguala o melhor recall do conjunto de avaliação e não injeta o ruído do
      trigrama nas consultas que a FTS já resolve.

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
    strategy = Keyword.get(opts, :strategy, :fallback)
    only = Keyword.get(opts, :only, :all)
    load_ids = Keyword.get_lazy(opts, :data_load_ids, &indexed_load_ids/0)

    case strategy do
      :fts -> fts_search(query, load_ids, limit, only)
      :trigram -> trigram_search(query, load_ids, limit, only)
      :hybrid -> hybrid_search(query, load_ids, limit, only)
      :fallback -> fallback_search(query, load_ids, limit, only)
    end
  end

  # Nota não é candidato: não se classifica um produto como sendo uma nota. O
  # filtro vai na consulta, e não depois do corte, para que dez notas no topo não
  # devolvam dois candidatos.
  defp only_filter(:codes), do: dynamic([c], not is_nil(c.ncm_code_id))
  defp only_filter(:all), do: dynamic([_c], true)

  defp fts_search(query, load_ids, limit, only) do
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
            where: ^only_filter(only),
            order_by: [
              desc: selected_as(:score),
              desc_nulls_last: fragment("length(?)", n.code),
              asc: c.id
            ],
            limit: ^limit,
            select: %{
              citation: c.citation,
              code: n.code,
              code_formatted: fragment("? ->> 'Codigo'", n.payload),
              description: n.description,
              chapter: c.chapter,
              content: c.content,
              score:
                selected_as(
                  fragment("ts_rank(content_tsv, to_tsquery('portuguese_unaccent', ?))", ^terms),
                  :score
                )
            }
        )
        |> tag(:fts)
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

  defp trigram_search(query, load_ids, limit, only) do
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
        where: ^only_filter(only),
        order_by: [
          desc: selected_as(:score),
          desc_nulls_last: fragment("length(?)", n.code),
          asc: c.id
        ],
        limit: ^limit,
        select: %{
          citation: c.citation,
          code: n.code,
          code_formatted: fragment("? ->> 'Codigo'", n.payload),
          description: n.description,
          chapter: c.chapter,
          content: c.content,
          score: selected_as(fragment("word_similarity(?, ?)", ^folded, c.content_folded), :score)
        }
    )
    |> tag(:trigram)
  end

  # A origem viaja com o dado, e não como rótulo passado à fusão por fora: assim
  # um resultado sabe sozinho de onde veio, e `fuse/2` só precisa juntar.
  defp tag(results, leg), do: Enum.map(results, &Map.put(&1, :matched_by, [leg]))

  # Cada perna traz mais candidatos do que o resultado final: fundir duas listas
  # já cortadas no limite descartaria justamente o item que uma delas colocou em
  # décimo e a outra em primeiro.
  @rrf_k 60
  @rrf_overfetch 3

  defp hybrid_search(query, load_ids, limit, only) do
    candidates = limit * @rrf_overfetch

    [
      fts_search(query, load_ids, candidates, only),
      trigram_search(query, load_ids, candidates, only)
    ]
    |> fuse()
    |> Enum.take(limit)
  end

  # Trigrama como **rede**, não como co-ranqueador.
  #
  # Medindo "ventilador de parede": a FTS põe o código certo em primeiro, e o
  # trigrama põe "Radiadores de ferro fundido" em primeiro, porque "parede" e
  # "partes" compartilham trigramas. Fundir sempre deixa esse ruído entrar nas
  # consultas que a FTS já resolve; usar o trigrama só quando a FTS volta vazia
  # captura a cobertura dele sem pagar o custo.
  defp fallback_search(query, load_ids, limit, only) do
    case fts_search(query, load_ids, limit, only) do
      [] -> trigram_fallback(query, load_ids, limit, only)
      results -> results
    end
  end

  # A rede só vale quando havia o que buscar.
  #
  # Consulta só de palavra vazia — "de", "para", "com" — não *falhou* na FTS: ela
  # não tinha termo nenhum. Jogá-la no trigrama casaria com qualquer linha que
  # contenha a preposição, que é quase todas. Distinguir "não achei" de "não havia
  # o que procurar" é a diferença inteira.
  #
  # Quem decide isso é o Postgres, com o **mesmo dicionário** do índice, e não uma
  # lista de palavras vazias mantida aqui: duplicar o dicionário é como os dois
  # lados passam a discordar. Nem um piso de tamanho serviria — "para" tem quatro
  # letras e é palavra vazia; "TV" tem duas e não é.
  #
  # Custa uma consulta, e só no caminho em que a FTS voltou vazia.
  defp trigram_fallback(query, load_ids, limit, only) do
    if searchable_terms?(query) do
      trigram_search(query, load_ids, limit, only)
    else
      []
    end
  end

  defp searchable_terms?(query) do
    case or_query(query) do
      "" ->
        false

      terms ->
        %Postgrex.Result{rows: [[tsquery]]} =
          Repo.query!("SELECT to_tsquery('portuguese_unaccent', $1)::text", [terms])

        tsquery != ""
    end
  end

  @doc """
  Reciprocal Rank Fusion: soma `1/(k + posição)` de cada ranqueamento.

  `k` amortece as primeiras posições — sem ele, o primeiro lugar de um
  ranqueamento valeria o dobro do segundo, e uma perna confiante passaria por
  cima do consenso das outras. 60 é o valor da literatura, e é o padrão aqui
  porque não temos medição que justifique outro.

  Pública e pura para que a fusão seja testável sem banco, e para que a terceira
  perna — embedding — entre sem mexer nela.

  Junta também o `matched_by` de cada entrada. Não é enfeite: é a única afirmação
  de confiança que dá para fazer sem calibração. Os scores das pernas vivem em
  escalas incomparáveis — medindo "ventilador de parede", a FTS pôs o código certo
  em primeiro com **0,0737** e o trigrama pôs "Radiadores de ferro fundido" em
  primeiro com **0,70**. Dizer quais pernas concordaram é fato; traduzir isso em
  "87% de confiança" seria invenção.
  """
  @spec fuse([[result()]], pos_integer()) :: [result()]
  def fuse(rankings, k \\ @rrf_k) do
    rankings
    |> Enum.flat_map(&Enum.with_index(&1, 1))
    |> Enum.group_by(fn {result, _position} -> result.citation end)
    |> Enum.map(fn {_citation, entries} ->
      score =
        Enum.reduce(entries, 0.0, fn {_result, position}, acc -> acc + 1 / (k + position) end)

      matched_by =
        entries
        |> Enum.flat_map(fn {result, _position} -> result.matched_by end)
        |> Enum.uniq()
        |> Enum.sort()

      {result, _position} = hd(entries)
      %{result | score: score, matched_by: matched_by}
    end)
    |> Enum.sort_by(&{-&1.score, &1.citation})
  end

  @typedoc """
  Um candidato a classificação, com a justificativa que governa o capítulo dele.
  """
  @type candidate :: %{
          code: String.t(),
          code_formatted: String.t() | nil,
          description: String.t(),
          path: String.t(),
          chapter: integer(),
          score: float(),
          matched_by: [:fts | :trigram],
          notes: [Taxation.TipiNote.t()]
        }

  @doc """
  Candidatos a classificação para uma descrição de produto, cada um com as notas
  que governam o capítulo dele.

  **Candidatos, não classificação.** Nenhum modelo decide nada aqui: é
  recuperação ordenada, e o nome diz isso para não prometer o que não entrega.

  ## Duas fases, e a segunda não é recuperação

  As notas não vêm do ranqueamento, vêm de **consulta por capítulo**. A nota diz
  *"o presente Capítulo não compreende..."* e nunca nomeia o produto — não há
  sinal ligando "tênis de corrida" ao texto da Nota 1 do Capítulo 64, e nenhum
  modelo inventa semelhança que não existe. Foi exatamente por isso que
  `note_recall` deu zero enquanto notas e códigos disputavam o mesmo
  ranqueamento: era a corrida errada.

  Então: recupera o código, depois busca as notas do capítulo dele. É o que um
  profissional faz.

  ## O que não vem junto

  **Alíquota.** Ela depende de o código estar certo, e aqui são palpites
  ordenados. Pendurar um número específico num candidato incerto é a forma exata
  do erro que este projeto existe para não repetir. Quem escolheu um código
  chama `/ipi`.
  """
  @spec candidates(String.t(), keyword()) ::
          {:ok, %{candidates: [candidate()], sources: [DataLoad.t()]}} | {:error, :no_index}
  def candidates(query, opts \\ []) when is_binary(query) do
    loads = indexed_loads()

    if Enum.any?(loads, &(&1.source == :ncm)) do
      results =
        search(query,
          limit: Keyword.get(opts, :limit, 10),
          strategy: Keyword.get(opts, :strategy, :fallback),
          data_load_ids: Enum.map(loads, & &1.id),
          only: :codes
        )

      tipi_load = Enum.find(loads, &(&1.source == :tipi))

      {:ok, %{candidates: with_notes(results, tipi_load), sources: loads}}
    else
      # Sem a nomenclatura indexada não há candidato a devolver, e `{:ok, []}`
      # diria "procurei e não achei" — que é outra coisa.
      {:error, :no_index}
    end
  end

  # Uma consulta de notas para todos os capítulos de uma vez, não uma por
  # candidato: dez resultados do capítulo 85 são dez vezes a mesma consulta.
  defp with_notes([], _tipi_load), do: []

  defp with_notes(results, tipi_load) do
    notes_by_chapter =
      results
      |> Enum.map(& &1.chapter)
      |> Enum.uniq()
      |> notes_by_chapter(tipi_load)

    Enum.map(results, fn result ->
      %{
        code: result.code,
        code_formatted: result.code_formatted,
        description: result.description,
        path: result.content,
        chapter: result.chapter,
        score: result.score,
        matched_by: result.matched_by,
        notes: Map.get(notes_by_chapter, result.chapter, [])
      }
    end)
  end

  # A carga da TIPI vem **de cima**, já resolvida, e não de um segundo
  # `current_index/1`. Resolver duas vezes abriria espaço para uma reindexação
  # entre uma chamada e outra fazer a resposta citar uma edição que não a
  # produziu — e `sources` estaria mentindo sem nenhum erro aparecer.
  #
  # Sem TIPI indexada, candidato sem nota — e não erro. A classificação não
  # depende da justificativa para existir; ela fica é pior.
  defp notes_by_chapter(_chapters, nil), do: %{}

  defp notes_by_chapter(chapters, %DataLoad{} = tipi_load) do
    tipi_load
    |> Taxation.notes_for_chapter(chapters)
    |> Enum.group_by(& &1.chapter)
  end

  @doc """
  A edição **buscável** mais recente de uma fonte.

  Irmã do `Taxation.load_for/2`: lá o filtro é vigência na data pedida, aqui é ter
  conteúdo indexado. A busca não tem data de referência — recupera do que existe
  hoje, e a resposta cita de qual edição veio.

  ## A ordenação é por edição, não por quando foi indexada

  Ordenar por `indexed_at` responde "a última que indexamos", que não é a
  pergunta. Duas cargas pendentes indexadas fora de ordem — a antiga depois da
  nova — fariam a antiga virar a corrente, e a busca passaria a responder por uma
  edição superada sem nada denunciar. Medi: com a nova indexada às 10h e a antiga
  às 11h, a versão anterior desta função devolvia a antiga.

  É o mesmo erro de confundir tempo de transação com tempo de edição que a
  resolução de alíquota já tinha cometido, aparecendo de novo na recuperação.

  `valid_from` primeiro, para a TIPI, onde a edição se identifica; `downloaded_at`
  decide para a NCM, que não declara vigência de carga e onde os nulos empatam.
  """
  @spec current_index(atom()) :: {:ok, DataLoad.t()} | {:error, :no_index}
  def current_index(source) do
    query =
      from d in DataLoad,
        where: d.source == ^source and not is_nil(d.indexed_at),
        order_by: [desc_nulls_last: d.valid_from, desc: d.downloaded_at, desc: d.id],
        limit: 1

    case Repo.one(query) do
      nil -> {:error, :no_index}
      data_load -> {:ok, data_load}
    end
  end

  @doc """
  A edição buscável de cada fonte, uma por fonte.

  São exatamente as cargas que respondem por uma busca, e é delas que sai o bloco
  `sources` da resposta. Por isso elas se resolvem **uma vez** e viajam adiante:
  reconsultar para montar a proveniência permitiria que uma reindexação no meio
  fizesse a resposta citar uma edição diferente da que a produziu.
  """
  @spec indexed_loads() :: [DataLoad.t()]
  def indexed_loads do
    Repo.all(
      from d in DataLoad,
        where: not is_nil(d.indexed_at),
        distinct: [d.source],
        # Mesma ordenação do `current_index/1`. Ordenar por `indexed_at` aqui
        # teria o mesmo defeito: indexar uma edição antiga depois de uma nova
        # faria a busca passar a responder pela antiga.
        order_by: [
          asc: d.source,
          desc_nulls_last: d.valid_from,
          desc: d.downloaded_at,
          desc: d.id
        ]
    )
  end

  defp indexed_load_ids, do: Enum.map(indexed_loads(), & &1.id)

  @doc """
  Indexa toda carga concluída que ainda não foi indexada, da mais nova para a mais
  antiga.

  Existe para ser **idempotente e sem argumento**, e isso é o que permite a um
  único worker servir de duas coisas ao mesmo tempo: o elo que a ingestão dispara
  para indexar logo, e a varredura periódica que pega o que o elo perdeu.

  Sem a varredura, um job de indexação perdido — fila podada, deploy no meio,
  falha esgotando as tentativas — deixaria a carga com `indexed_at` nulo para
  sempre, e a busca seguiria respondendo pela edição anterior **sem nada
  denunciar**. É o modo de falha central deste projeto entrando por outra porta.

  Aborta na primeira carga que falhar, em vez de seguir e somar erros: cada carga
  é a sua própria transação, então o que já entrou está durável, e a próxima
  execução retoma de onde parou justamente por ser idempotente.
  """
  @spec index_pending() :: {:ok, [DataLoad.t()]} | {:error, term()}
  def index_pending do
    pending_loads()
    |> Enum.reduce_while({:ok, []}, fn data_load, {:ok, indexed} ->
      case index_load(data_load) do
        {:ok, updated} -> {:cont, {:ok, [updated | indexed]}}
        {:error, reason} -> {:halt, {:error, {data_load.id, reason}}}
      end
    end)
    |> case do
      {:ok, indexed} -> {:ok, Enum.reverse(indexed)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  As cargas concluídas e ainda não indexadas, **da mais nova para a mais antiga**.

  A ordem importa porque a varredura aborta na primeira falha: se só der para
  indexar uma parte, que seja a edição pela qual a busca vai responder. Indexando
  da mais antiga para a mais nova, uma falha no meio deixaria a corrente de fora
  e a busca seguiria servindo conteúdo superado.

  Filtra por fonte indexável para que uma carga de fonte sem estratégia — NESH,
  quando existir — não trave a varredura para sempre.
  """
  @spec pending_loads() :: [DataLoad.t()]
  def pending_loads do
    Repo.all(
      from d in DataLoad,
        where: d.source in ^@indexable and not is_nil(d.completed_at) and is_nil(d.indexed_at),
        order_by: [desc_nulls_last: d.valid_from, desc: d.downloaded_at, desc: d.id]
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
