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
end
