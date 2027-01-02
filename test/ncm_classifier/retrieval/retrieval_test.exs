defmodule NcmClassifier.RetrievalTest do
  @moduledoc """
  A montagem do corpus.

  O que está sob teste aqui não é "gravou linhas": é que cada chunk carrega a
  **citação certa**, o texto da **edição certa** e que a carga só se declara
  buscável quando há o que buscar.
  """

  use NcmClassifier.DataCase, async: true

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Retrieval
  alias NcmClassifier.Retrieval.Chunk
  alias NcmClassifier.Sources.DataLoad

  defp ncm_load(attrs \\ %{}), do: completed_data_load_fixture(Map.merge(%{source: :ncm}, attrs))

  defp seed_equinos(load) do
    for {code, description} <- [
          {"01", "Animais vivos."},
          {"0101", "Cavalos, asininos e muares, vivos."},
          {"01012", "- Cavalos:"},
          {"01012100", "-- Reprodutores de raça pura"}
        ] do
      ncm_code_fixture(load, %{
        code: code,
        description: description,
        payload: %{"Codigo" => dotted(code)}
      })
    end
  end

  defp dotted("01012100"), do: "0101.21.00"
  defp dotted(code), do: code

  # Carimba `indexed_at` com valor controlado. Necessário porque `index_load/1`
  # usa `utc_now` truncado ao segundo, e dois `index_load` no mesmo teste caem no
  # mesmo segundo — o empate mascararia a ordenação por edição.
  defp stamp(%DataLoad{} = load, at) do
    load |> DataLoad.index_changeset(%{indexed_at: at}) |> Repo.update!()
  end

  defp chunks_of(%DataLoad{} = load) do
    Repo.all(from c in Chunk, where: c.data_load_id == ^load.id, order_by: c.id)
  end

  describe "index_load/1 — códigos NCM" do
    test "um chunk por código, com o caminho inteiro como conteúdo" do
      load = ncm_load()
      seed_equinos(load)

      assert {:ok, _indexed} = Retrieval.index_load(load)

      chunks = chunks_of(load)
      assert length(chunks) == 4

      folha = Enum.find(chunks, &(&1.citation == "NCM 0101.21.00"))

      assert folha.content ==
               "Animais vivos. > Cavalos, asininos e muares, vivos. > Cavalos > Reprodutores de raça pura"
    end

    test "a citação usa a forma pontuada que a fonte publica" do
      load = ncm_load()
      seed_equinos(load)

      assert {:ok, _} = Retrieval.index_load(load)

      assert "NCM 0101.21.00" in Enum.map(chunks_of(load), & &1.citation)
    end

    test "sem a forma pontuada no payload, a citação cai no código cru" do
      # Ainda identifica a linha; é pior de ler e melhor do que não citar.
      load = ncm_load()
      ncm_code_fixture(load, %{code: "01012100", payload: %{}})

      assert {:ok, _} = Retrieval.index_load(load)
      assert [%{citation: "NCM 01012100"}] = chunks_of(load)
    end

    test "o capítulo vem dos dois primeiros dígitos" do
      load = ncm_load()
      seed_equinos(load)

      assert {:ok, _} = Retrieval.index_load(load)
      assert Enum.map(chunks_of(load), & &1.chapter) |> Enum.uniq() == [1]
    end

    test "cada chunk aponta para o código que o originou" do
      load = ncm_load()
      [_capitulo, _posicao, _sub, folha] = seed_equinos(load)

      assert {:ok, _} = Retrieval.index_load(load)

      chunk = Enum.find(chunks_of(load), &(&1.ncm_code_id == folha.id))
      assert chunk.citation == "NCM 0101.21.00"
      assert chunk.tipi_note_id == nil
    end
  end

  describe "index_load/1 — o texto é o da edição indexada" do
    test "duas edições com descrições diferentes geram conteúdos diferentes" do
      # O caminho de um código se monta com o mapa **daquela** carga. Usar o de
      # outra edição produziria um texto que nunca foi publicado.
      antiga = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      ncm_code_fixture(antiga, %{code: "01", description: "Animais vivos."})
      ncm_code_fixture(antiga, %{code: "0101", description: "Cavalos, redação antiga."})

      nova = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})
      ncm_code_fixture(nova, %{code: "01", description: "Animais vivos."})
      ncm_code_fixture(nova, %{code: "0101", description: "Cavalos, redação nova."})

      assert {:ok, _} = Retrieval.index_load(antiga)
      assert {:ok, _} = Retrieval.index_load(nova)

      conteudos = fn load -> load |> chunks_of() |> Enum.map(& &1.content) end

      assert "Animais vivos. > Cavalos, redação antiga." in conteudos.(antiga)
      assert "Animais vivos. > Cavalos, redação nova." in conteudos.(nova)
      refute "Animais vivos. > Cavalos, redação nova." in conteudos.(antiga)
    end
  end

  describe "index_load/1 — notas da TIPI" do
    test "um chunk por nota, com a citação profissional" do
      load = tipi_load_fixture()
      tipi_note_fixture(load, %{kind: :chapter, chapter: 22, number: "1", sequence: 1})

      tipi_note_fixture(load, %{
        kind: :complementary,
        chapter: 22,
        number: "22-1",
        text: "NC (22-1) Ficam reduzidas as alíquotas.",
        sequence: 2
      })

      assert {:ok, _} = Retrieval.index_load(load)

      assert Enum.map(chunks_of(load), & &1.citation) == [
               "Capítulo 22, Nota 1",
               "Capítulo 22, NC 22-1"
             ]
    end

    test "o texto da nota entra como está" do
      load = tipi_load_fixture()
      texto = "1.-O presente Capítulo não compreende: a)A água do mar (posição 25.01);"
      tipi_note_fixture(load, %{text: texto})

      assert {:ok, _} = Retrieval.index_load(load)
      assert [%{content: ^texto}] = chunks_of(load)
    end

    test "nota de seção fica sem capítulo" do
      load = tipi_load_fixture()
      tipi_note_fixture(load, %{kind: :section, chapter: nil, section: "IV", number: "1"})

      assert {:ok, _} = Retrieval.index_load(load)
      assert [%{chapter: nil, citation: "Seção IV, Nota 1"}] = chunks_of(load)
    end
  end

  describe "index_load/1 — quando não indexar" do
    test "carga incompleta é recusada" do
      # Chunk de dados que ainda podiam ser revertidos não significa nada.
      aberta = data_load_fixture(%{source: :ncm})

      assert {:error, :load_not_completed} = Retrieval.index_load(aberta)
      assert chunks_of(aberta) == []
    end

    test "carga já indexada não duplica" do
      load = ncm_load()
      seed_equinos(load)

      assert {:ok, indexed} = Retrieval.index_load(load)
      assert {:ok, _} = Retrieval.index_load(indexed)

      assert length(chunks_of(load)) == 4
    end

    test "fonte sem estratégia de indexação é recusada por nome" do
      load = completed_data_load_fixture(%{source: :nesh})

      assert {:error, {:source_not_indexable, :nesh}} = Retrieval.index_load(load)
    end
  end

  describe "index_load/1 — o carimbo" do
    test "indexed_at marca a carga como buscável" do
      load = ncm_load()
      seed_equinos(load)

      assert load.indexed_at == nil
      assert {:ok, indexed} = Retrieval.index_load(load)
      assert %DateTime{} = indexed.indexed_at
      assert Repo.get!(DataLoad, load.id).indexed_at != nil
    end

    test "carga sem nada para indexar ainda assim é carimbada" do
      # Uma edição vazia é buscável e não acha nada — que é diferente de uma
      # edição que a busca ignora porque ainda não foi indexada.
      load = ncm_load()

      assert {:ok, indexed} = Retrieval.index_load(load)
      assert %DateTime{} = indexed.indexed_at
      assert chunks_of(load) == []
    end
  end

  describe "a busca de base enxerga o que foi indexado" do
    test "acha pelo caminho, sem acento e no singular" do
      # O conteúdo diz "Águas minerais"; a consulta diz "aguas minerais". A dobra
      # de acento mora na configuração `portuguese_unaccent`, então os dois lados
      # concordam sem a aplicação normalizar nada.
      load = ncm_load()
      ncm_code_fixture(load, %{code: "22", description: "Bebidas e vinagres."})

      # O `payload` vai explícito porque o padrão da fixture traz `Codigo`
      # pontuado de outro código — e é dele que a citação sai.
      ncm_code_fixture(load, %{
        code: "22011000",
        description: "-- Águas minerais e águas gaseificadas",
        payload: %{"Codigo" => "2201.10.00"}
      })

      assert {:ok, _} = Retrieval.index_load(load)

      achados =
        Repo.all(
          from c in Chunk,
            where:
              c.data_load_id == ^load.id and
                fragment(
                  "? @@ plainto_tsquery('portuguese_unaccent', ?)",
                  c.content_tsv,
                  ^"aguas minerais"
                ),
            select: c.citation
        )

      assert achados == ["NCM 2201.10.00"]
    end
  end

  describe "search/2 — a linha de base" do
    setup do
      load = ncm_load()

      ncm_code_fixture(load, %{code: "85", description: "Máquinas e aparelhos elétricos"})

      ncm_code_fixture(load, %{
        code: "8516",
        description: "- Fornos de micro-ondas e outros aparelhos"
      })

      ncm_code_fixture(load, %{
        code: "85165000",
        description: "-- Fornos de micro-ondas",
        payload: %{"Codigo" => "8516.50.00"}
      })

      {:ok, indexed} = Retrieval.index_load(load)
      %{load: indexed}
    end

    test "acha pelo texto do caminho e devolve o código junto" do
      assert [%{citation: "NCM 8516.50.00", code: "85165000"} | _] =
               Retrieval.search("forno de micro-ondas")
    end

    test "o mais específico vem antes do mais genérico" do
      # A posição e o item carregam ambos "micro-ondas", porque o caminho leva os
      # ancestrais junto. O que os separa é o `ts_rank`.
      #
      # O capítulo `85` **não** casa: o caminho de um código leva os pais dele,
      # nunca os filhos.
      codes = Retrieval.search("fornos de micro-ondas") |> Enum.map(& &1.code)

      refute "85" in codes
      assert Enum.find_index(codes, &(&1 == "85165000")) < Enum.find_index(codes, &(&1 == "8516"))
    end

    test "respeita o limite" do
      assert length(Retrieval.search("micro-ondas", limit: 1)) == 1
    end

    test "consulta que não casa com nada devolve lista vazia" do
      assert Retrieval.search("submarino nuclear") == []
    end

    test "consulta só de palavra vazia não estoura" do
      # `plainto_tsquery` de stopword devolve consulta vazia, que não casa com
      # nada — e é isso que tem de acontecer, em vez de erro.
      assert Retrieval.search("de") == []
      assert Retrieval.search("") == []
    end

    test "busca só nas cargas pedidas", %{load: load} do
      outra = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      ncm_code_fixture(outra, %{code: "85165000", description: "-- Fornos de micro-ondas"})
      {:ok, outra} = Retrieval.index_load(outra)

      assert length(Retrieval.search("micro-ondas", data_load_ids: [load.id])) == 2
      assert length(Retrieval.search("micro-ondas", data_load_ids: [outra.id])) == 1
    end

    test "carga ingerida e não indexada fica de fora" do
      # É a razão de `indexed_at` existir: responder por uma edição sem conteúdo
      # traria de volta o problema da edição errada, agora sem nem uma data para
      # denunciar.
      nao_indexada = ncm_load(%{downloaded_at: ~U[2026-12-30 00:00:00Z]})
      ncm_code_fixture(nao_indexada, %{code: "85166000", description: "-- Outros fornos"})

      codes = Retrieval.search("fornos") |> Enum.map(& &1.code)

      refute "85166000" in codes

      # E — o que importa mais — a edição indexada **continua** respondendo. Sem
      # esta metade, a carga nova sem chunk poderia virar "a" edição da fonte e a
      # busca devolveria vazio, sem nada denunciar: o código ausente estaria
      # ausente de qualquer jeito.
      assert "85165000" in codes
    end

    test "nota e código concorrem no mesmo ranqueamento" do
      tipi = tipi_load_fixture()

      tipi_note_fixture(tipi, %{
        chapter: 85,
        number: "1",
        text: "O presente Capítulo não compreende fornos de micro-ondas industriais."
      })

      {:ok, _} = Retrieval.index_load(tipi)

      citations = Retrieval.search("forno de micro-ondas") |> Enum.map(& &1.citation)

      assert "NCM 8516.50.00" in citations
      assert "Capítulo 85, Nota 1" in citations
    end
  end

  describe "current_index/1" do
    test "é a edição indexada mais recente" do
      antiga = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      {:ok, _} = Retrieval.index_load(antiga)

      nova = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})
      {:ok, nova} = Retrieval.index_load(nova)

      assert {:ok, atual} = Retrieval.current_index(:ncm)
      assert atual.id == nova.id
    end

    test "a edição mais nova vence mesmo indexada antes da mais antiga" do
      # Duas cargas pendentes indexadas fora de ordem. Ordenando por `indexed_at`,
      # a antiga viraria a corrente e a busca passaria a responder por uma edição
      # superada — o mesmo erro de confundir tempo de transação com tempo de
      # edição que a resolução de alíquota já tinha cometido.
      nova = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})
      antiga = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})

      {:ok, indexada_antes} = Retrieval.index_load(nova)
      {:ok, indexada_depois} = Retrieval.index_load(antiga)

      stamp(indexada_antes, ~U[2027-01-01 10:00:00Z])
      stamp(indexada_depois, ~U[2027-01-01 11:00:00Z])

      assert {:ok, atual} = Retrieval.current_index(:ncm)
      assert atual.id == nova.id
    end

    test "a busca também responde pela edição, não pela última indexada" do
      nova = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})
      ncm_code_fixture(nova, %{code: "85165000", description: "-- Fornos de micro-ondas"})

      antiga = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      ncm_code_fixture(antiga, %{code: "85166000", description: "-- Outros fornos"})

      {:ok, nova} = Retrieval.index_load(nova)
      {:ok, antiga} = Retrieval.index_load(antiga)

      # Os carimbos vão à mão: `index_load/1` usa `utc_now` truncado ao segundo, e
      # num teste rápido as duas cargas ficam com o mesmo `indexed_at` — o empate
      # esconderia justamente a ordenação que este teste existe para fixar.
      stamp(nova, ~U[2027-01-01 10:00:00Z])
      stamp(antiga, ~U[2027-01-01 11:00:00Z])

      codes = Retrieval.search("fornos") |> Enum.map(& &1.code)

      assert "85165000" in codes
      refute "85166000" in codes
    end

    test "ignora carga ingerida e não indexada" do
      indexada = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      {:ok, indexada} = Retrieval.index_load(indexada)

      ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})

      assert {:ok, atual} = Retrieval.current_index(:ncm)
      assert atual.id == indexada.id
    end

    test "sem índice algum, diz que não há" do
      ncm_load()

      assert {:error, :no_index} = Retrieval.current_index(:ncm)
    end
  end

  describe "search/2 — OU em vez de E" do
    setup do
      load = ncm_load()
      ncm_code_fixture(load, %{code: "85", description: "Máquinas e aparelhos elétricos"})

      ncm_code_fixture(load, %{
        code: "85165000",
        description: "-- Fornos de micro-ondas",
        payload: %{"Codigo" => "8516.50.00"}
      })

      {:ok, indexed} = Retrieval.index_load(load)
      %{load: indexed}
    end

    test "palavra que a nomenclatura não usa não elimina o resultado" do
      # O bug que a primeira medição achou. Com `plainto_tsquery`, que liga por
      # E, "forno de micro-ondas" achava e "forno de micro-ondas para cozinha"
      # não achava **nada** — nenhum chunk contém "cozinha". Descrição de produto
      # de gente sempre tem palavra que a tabela não tem.
      assert [%{code: "85165000"} | _] = Retrieval.search("forno de micro-ondas para cozinha")
    end

    test "mais termos casando ranqueia mais alto" do
      # Com OU, a palavra sobrando deixa de eliminar e passa a só não somar. O
      # que separa os resultados é o `ts_rank`.
      [primeiro | _] = Retrieval.search("fornos de micro-ondas elétricos")
      assert primeiro.code == "85165000"
    end

    test "consulta sem nenhum termo utilizável devolve lista vazia" do
      # `to_tsquery` com string vazia é erro de sintaxe no Postgres, não lista
      # vazia — por isso o caso é barrado antes de chegar lá.
      assert Retrieval.search("") == []
      assert Retrieval.search("   ") == []
      assert Retrieval.search("!!! ???") == []
    end
  end

  describe "or_query/1" do
    test "liga os termos por OU" do
      assert Retrieval.or_query("forno de micro-ondas") == "forno | de | micro | ondas"
    end

    test "descarta pontuação, que quebraria a sintaxe do tsquery" do
      assert Retrieval.or_query("motor 1.6, 16v (flex)") == "motor | 1 | 6 | 16v | flex"
    end

    test "consulta vazia vira string vazia" do
      assert Retrieval.or_query("") == ""
      assert Retrieval.or_query("- : !") == ""
    end
  end

  describe "search/2 — trigrama cobre o que a busca por termo não cobre" do
    setup do
      load = ncm_load()
      ncm_code_fixture(load, %{code: "85", description: "Máquinas e aparelhos elétricos"})

      ncm_code_fixture(load, %{
        code: "85165000",
        description: "-- Fornos de micro-ondas",
        payload: %{"Codigo" => "8516.50.00"}
      })

      {:ok, indexed} = Retrieval.index_load(load)
      %{load: indexed}
    end

    test "acha apesar do hífen faltando, que a FTS perde inteiro" do
      # `microondas` vira um lexema só, que não casa com `micro` nem com `ondas`.
      # Para a busca por termo é uma palavra desconhecida; para trigrama é quase a
      # mesma sequência de caracteres.
      #
      # Erro de digitação e variação de grafia são o território do trigrama —
      # depois que a mudança para OU já cobriu o plural irregular, que era o
      # motivo original de trazê-lo.
      assert Retrieval.search("microondas", strategy: :fts) == []

      assert [%{code: "85165000"} | _] = Retrieval.search("microondas", strategy: :trigram)
    end

    test "dobra o acento e a caixa dos dois lados" do
      # O conteúdo tem "elétricos". A consulta vai acentuada e em caixa alta, que
      # é o lado que só casa se a dobra também acontecer **na consulta** — o
      # conteúdo sozinho dobrado não basta.
      assert Retrieval.search("ELÉTRICOS", strategy: :trigram) != []
      assert Retrieval.search("eletricos", strategy: :trigram) != []
    end

    test "o híbrido acha o que só uma das pernas acha" do
      assert [%{code: "85165000"} | _] = Retrieval.search("microondas", strategy: :hybrid)
    end
  end

  describe "pending_loads/0 e index_pending/0" do
    test "a mais nova vem primeiro" do
      # A varredura aborta na primeira falha. Se só der para indexar uma parte,
      # que seja a edição pela qual a busca vai responder.
      antiga = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      nova = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})

      assert [primeira, segunda] = Retrieval.pending_loads()
      assert primeira.id == nova.id
      assert segunda.id == antiga.id
    end

    test "carga indexada sai da lista" do
      load = ncm_load()
      assert [_] = Retrieval.pending_loads()

      {:ok, _} = Retrieval.index_load(load)
      assert [] = Retrieval.pending_loads()
    end

    test "index_pending indexa todas e devolve as cargas carimbadas" do
      primeira = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      ncm_code_fixture(primeira, %{code: "01", description: "Animais vivos."})

      segunda = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})
      ncm_code_fixture(segunda, %{code: "01", description: "Animais vivos."})

      assert {:ok, indexadas} = Retrieval.index_pending()
      assert length(indexadas) == 2
      assert Enum.all?(indexadas, &match?(%DateTime{}, &1.indexed_at))
      assert Retrieval.pending_loads() == []
    end

    test "sem pendência devolve lista vazia" do
      assert {:ok, []} = Retrieval.index_pending()
    end
  end

  describe "candidates/2" do
    setup do
      ncm = ncm_load()
      ncm_code_fixture(ncm, %{code: "85", description: "Máquinas e aparelhos elétricos"})

      ncm_code_fixture(ncm, %{
        code: "85165000",
        description: "-- Fornos de micro-ondas",
        payload: %{"Codigo" => "8516.50.00"}
      })

      {:ok, ncm} = Retrieval.index_load(ncm)
      %{ncm: ncm}
    end

    test "devolve o candidato com código, descrição publicada e caminho derivado" do
      assert {:ok, %{candidates: [primeiro | _]}} = Retrieval.candidates("forno de micro-ondas")

      assert primeiro.code == "85165000"
      assert primeiro.code_formatted == "8516.50.00"
      # `description` é o que a fonte publicou; `path` é o que nós derivamos e o
      # que de fato foi casado. Fundir os dois apagaria a distinção.
      assert primeiro.description == "-- Fornos de micro-ondas"
      assert primeiro.path =~ "Máquinas e aparelhos elétricos > Fornos de micro-ondas"
      assert primeiro.matched_by == [:fts]
    end

    test "nota nunca é candidato" do
      # Não se classifica um produto como sendo uma nota. E o filtro está na
      # consulta, não depois do corte: notas no topo roubariam vagas.
      tipi = tipi_load_fixture()

      tipi_note_fixture(tipi, %{
        chapter: 85,
        number: "1",
        text: "O presente Capítulo não compreende fornos de micro-ondas industriais."
      })

      {:ok, _} = Retrieval.index_load(tipi)

      assert {:ok, %{candidates: candidatos}} = Retrieval.candidates("forno de micro-ondas")
      assert candidatos != []
      assert Enum.all?(candidatos, &(&1.code != nil))
    end

    test "anexa as notas do capítulo do candidato" do
      tipi = tipi_load_fixture()
      tipi_note_fixture(tipi, %{chapter: 85, number: "1", sequence: 1})
      tipi_note_fixture(tipi, %{chapter: 85, number: "2", sequence: 2})
      tipi_note_fixture(tipi, %{chapter: 22, number: "1", sequence: 3})
      {:ok, _} = Retrieval.index_load(tipi)

      assert {:ok, %{candidates: [primeiro | _]}} = Retrieval.candidates("forno de micro-ondas")

      assert Enum.map(primeiro.notes, & &1.number) == ["1", "2"]
      assert Enum.all?(primeiro.notes, &(&1.chapter == 85))
    end

    test "cada candidato recebe as notas do capítulo dele, não as de todos" do
      # Com candidatos de capítulos diferentes na mesma resposta, juntar as notas
      # num balaio só atribuiria a um candidato a regra que governa o outro — que
      # é pior do que não citar nada.
      # Mais nova que a carga do setup, senão a busca responderia por aquela —
      # a resolução de edição pega uma carga por fonte.
      outra = ncm_load(%{downloaded_at: ~U[2027-06-01 00:00:00Z]})
      ncm_code_fixture(outra, %{code: "85", description: "Aparelhos elétricos de aquecimento"})

      ncm_code_fixture(outra, %{
        code: "85165000",
        description: "-- Fornos elétricos de micro-ondas",
        payload: %{"Codigo" => "8516.50.00"}
      })

      ncm_code_fixture(outra, %{code: "73", description: "Obras de ferro ou aço"})

      ncm_code_fixture(outra, %{
        code: "73211100",
        description: "-- Fogões e fornos elétricos de cozinha",
        payload: %{"Codigo" => "7321.11.00"}
      })

      {:ok, _} = Retrieval.index_load(outra)

      tipi = tipi_load_fixture()
      tipi_note_fixture(tipi, %{chapter: 85, number: "85-a", sequence: 1})
      tipi_note_fixture(tipi, %{chapter: 73, number: "73-a", sequence: 2})
      {:ok, _} = Retrieval.index_load(tipi)

      assert {:ok, %{candidates: candidatos}} =
               Retrieval.candidates("fornos elétricos", limit: 10)

      por_codigo = Map.new(candidatos, &{&1.code, &1})

      assert Enum.map(por_codigo["85165000"].notes, & &1.number) == ["85-a"]
      assert Enum.map(por_codigo["73211100"].notes, & &1.number) == ["73-a"]
    end

    test "as notas vêm da edição indexada da TIPI, não de qualquer uma" do
      # Citar nota de uma edição e conteúdo de outra montaria uma resposta que
      # nenhuma edição publicou.
      antiga = tipi_load_fixture(%{valid_from: ~D[2023-01-01]})
      tipi_note_fixture(antiga, %{chapter: 85, number: "99", sequence: 1})

      atual = tipi_load_fixture(%{valid_from: ~D[2026-09-22]})
      tipi_note_fixture(atual, %{chapter: 85, number: "1", sequence: 1})

      {:ok, _} = Retrieval.index_load(antiga)
      {:ok, _} = Retrieval.index_load(atual)

      assert {:ok, %{candidates: [primeiro | _]}} = Retrieval.candidates("forno de micro-ondas")
      assert Enum.map(primeiro.notes, & &1.number) == ["1"]
    end

    test "sem TIPI indexada o candidato vem sem nota, e não em erro" do
      # A classificação não depende da justificativa para existir. Fica pior, não
      # impossível.
      assert {:ok, %{candidates: [primeiro | _]}} = Retrieval.candidates("forno de micro-ondas")
      assert primeiro.notes == []
      assert primeiro.code == "85165000"
    end

    test "capítulo sem nota devolve lista vazia, não nulo" do
      tipi = tipi_load_fixture()
      tipi_note_fixture(tipi, %{chapter: 22, number: "1"})
      {:ok, _} = Retrieval.index_load(tipi)

      assert {:ok, %{candidates: [primeiro | _]}} = Retrieval.candidates("forno de micro-ondas")
      assert primeiro.notes == []
    end

    test "respeita o limite" do
      assert {:ok, %{candidates: [_um]}} = Retrieval.candidates("micro-ondas", limit: 1)
    end

    test "consulta sem resultado devolve lista vazia, e isso é sucesso" do
      # "Não sei" é resposta. Quem traduz isso em `unsupported` é a camada HTTP.
      assert {:ok, %{candidates: []}} = Retrieval.candidates("submarino nuclear")
    end
  end

  describe "candidates/2 sem índice" do
    test "nenhuma fonte indexada é erro, não lista vazia" do
      # Lista vazia diria "procurei e não achei". A verdade é "não tenho o que
      # procurar" — e os dois merecem status HTTP diferentes.
      ncm_load()

      assert {:error, :no_index} = Retrieval.candidates("forno de micro-ondas")
    end
  end

  describe "search/2 — :fallback" do
    setup do
      load = ncm_load()

      ncm_code_fixture(load, %{
        code: "85165000",
        description: "-- Fornos de micro-ondas",
        payload: %{"Codigo" => "8516.50.00"}
      })

      {:ok, load} = Retrieval.index_load(load)
      %{load: load}
    end

    test "usa a FTS quando ela acha" do
      # E por isso não herda o ruído do trigrama nas consultas que a FTS resolve.
      assert [%{code: "85165000", matched_by: [:fts]} | _] =
               Retrieval.search("forno de micro-ondas", strategy: :fallback)
    end

    test "cai no trigrama só quando a FTS volta vazia" do
      assert Retrieval.search("microondas", strategy: :fts) == []

      assert [%{code: "85165000", matched_by: [:trigram]} | _] =
               Retrieval.search("microondas", strategy: :fallback)
    end

    test "nenhuma das duas achando devolve lista vazia" do
      assert Retrieval.search("submarino nuclear", strategy: :fallback) == []
    end

    test "consulta só de palavra vazia não cai no trigrama" do
      # "de" não *falhou* na FTS — não havia termo. Jogá-la no trigrama casaria
      # com qualquer linha que contenha a preposição, que é quase todas.
      #
      # E quem decide o que é palavra vazia é o Postgres, com o mesmo dicionário
      # do índice: "para" tem quatro letras e é vazia, "TV" tem duas e não é, então
      # nenhum piso de tamanho resolveria.
      assert Retrieval.search("de", strategy: :fallback) == []
      assert Retrieval.search("para", strategy: :fallback) == []
      assert Retrieval.search("de para com", strategy: :fallback) == []
      assert Retrieval.search("", strategy: :fallback) == []
      assert Retrieval.search("!!!", strategy: :fallback) == []
    end

    test "é o padrão de search/2 e de candidates/2" do
      assert Retrieval.search("microondas") != []
      assert {:ok, %{candidates: [_ | _]}} = Retrieval.candidates("microondas")
    end
  end

  describe "candidates/2 — o bloco sources" do
    test "devolve as edições que responderam, uma por fonte" do
      ncm = ncm_load()
      ncm_code_fixture(ncm, %{code: "01", description: "Animais vivos."})
      {:ok, ncm} = Retrieval.index_load(ncm)

      tipi = tipi_load_fixture()
      tipi_note_fixture(tipi)
      {:ok, tipi} = Retrieval.index_load(tipi)

      assert {:ok, %{sources: sources}} = Retrieval.candidates("animais vivos")

      assert Enum.map(sources, & &1.source) |> Enum.sort() == [:ncm, :tipi]
      assert Enum.map(sources, & &1.id) |> Enum.sort() == Enum.sort([ncm.id, tipi.id])
    end

    test "é a edição que respondeu, não a mais nova do banco" do
      # `sources` tem de descrever a resposta que saiu. Se ele reconsultasse, uma
      # carga nova e ainda não indexada apareceria como fonte de uma resposta que
      # ela não produziu.
      respondeu = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})
      ncm_code_fixture(respondeu, %{code: "01", description: "Animais vivos."})
      {:ok, respondeu} = Retrieval.index_load(respondeu)

      nao_indexada = ncm_load(%{downloaded_at: ~U[2027-06-01 00:00:00Z]})
      ncm_code_fixture(nao_indexada, %{code: "01", description: "Animais vivos."})

      assert {:ok, %{sources: [fonte]}} = Retrieval.candidates("animais vivos")
      assert fonte.id == respondeu.id
      refute fonte.id == nao_indexada.id
    end

    test "sem TIPI indexada, só a NCM aparece" do
      ncm = ncm_load()
      ncm_code_fixture(ncm, %{code: "01", description: "Animais vivos."})
      {:ok, _} = Retrieval.index_load(ncm)

      tipi_load_fixture()

      assert {:ok, %{sources: [fonte]}} = Retrieval.candidates("animais vivos")
      assert fonte.source == :ncm
    end

    test "consulta sem resultado ainda diz de qual edição não achou" do
      # Saber que a busca rodou contra a edição de dezembro é informação, mesmo
      # quando o resultado é "não sei".
      ncm = ncm_load()
      ncm_code_fixture(ncm, %{code: "01", description: "Animais vivos."})
      {:ok, ncm} = Retrieval.index_load(ncm)

      assert {:ok, %{candidates: [], sources: [fonte]}} =
               Retrieval.candidates("submarino nuclear")

      assert fonte.id == ncm.id
    end

    test "só a TIPI indexada é :no_index, não resposta vazia" do
      # Sem a nomenclatura não há candidato a devolver, e dizer "procurei e não
      # achei" seria falso: não havia onde procurar.
      tipi = tipi_load_fixture()
      tipi_note_fixture(tipi)
      {:ok, _} = Retrieval.index_load(tipi)

      assert {:error, :no_index} = Retrieval.candidates("animais vivos")
    end
  end
end
