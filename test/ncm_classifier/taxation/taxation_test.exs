defmodule NcmClassifier.TaxationTest do
  @moduledoc """
  A tax engine, e sobretudo os desfechos em que ela **não sabe**.

  Três dos ramos aqui não existem no dado real de hoje: a NCM e a TIPI
  concordam exatamente nos capítulos ingeridos, e só há uma edição no banco. São
  justamente os ramos que mais importam — o do capítulo fora do recorte e o da
  edição errada por data — e só fixture os produz. Sem estes testes, é código
  que ninguém nunca rodou.
  """

  use NcmClassifier.DataCase, async: true

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Taxation

  @today ~D[2026-12-28]

  describe "load_for/2 — qual edição responde pela data" do
    test "escolhe a de maior vigência que não ultrapassa a data" do
      _antiga = tipi_load_fixture(%{valid_from: ~D[2023-01-01]})
      meio = tipi_load_fixture(%{valid_from: ~D[2025-06-01]})
      _nova = tipi_load_fixture(%{valid_from: ~D[2026-09-22]})

      assert {:ok, escolhida} = Taxation.load_for(:tipi, ~D[2026-01-15])
      assert escolhida.id == meio.id
    end

    test "não escolhe pela data de download" do
      # O teste central do módulo. Uma edição antiga reingerida de um arquivo
      # guardado tem `downloaded_at` novo e vigência velha. Ordenar por
      # `downloaded_at` responderia a partir de uma tabela revogada — que é
      # exatamente a forma do bug que este projeto existe para não repetir.
      vigente =
        tipi_load_fixture(%{
          valid_from: ~D[2026-09-22],
          downloaded_at: ~U[2026-12-01 00:00:00Z]
        })

      _arquivada_reingerida =
        tipi_load_fixture(%{
          valid_from: ~D[2023-01-01],
          downloaded_at: ~U[2026-12-28 00:00:00Z]
        })

      assert {:ok, escolhida} = Taxation.load_for(:tipi, @today)
      assert escolhida.id == vigente.id
      assert escolhida.valid_from == ~D[2026-09-22]
    end

    test "duas cargas da mesma edição desempatam pelo download mais recente" do
      # Mesmo arquivo baixado duas vezes com bytes diferentes. Sem o segundo
      # critério de ordenação as duas empatam e o `Repo.one` estoura.
      _primeira =
        tipi_load_fixture(%{
          valid_from: ~D[2026-09-22],
          downloaded_at: ~U[2026-12-01 00:00:00Z]
        })

      segunda =
        tipi_load_fixture(%{
          valid_from: ~D[2026-09-22],
          downloaded_at: ~U[2026-12-20 00:00:00Z]
        })

      assert {:ok, escolhida} = Taxation.load_for(:tipi, @today)
      assert escolhida.id == segunda.id
    end

    test "ignora carga incompleta" do
      completa = tipi_load_fixture(%{valid_from: ~D[2023-01-01]})

      data_load_fixture(%{
        source: :tipi,
        valid_from: ~D[2026-09-22],
        valid_from_basis: :inferred
      })

      assert {:ok, escolhida} = Taxation.load_for(:tipi, @today)
      assert escolhida.id == completa.id
    end

    test "ignora carga de outra fonte" do
      completed_data_load_fixture(%{
        source: :ncm,
        valid_from: ~D[2026-09-22],
        valid_from_basis: :declared
      })

      assert {:error, :no_data_loaded} = Taxation.load_for(:tipi, @today)
    end

    test "ignora carga sem vigência" do
      # `NULL <= $1` é `NULL`, então ela nunca casa. É o caso da NCM, onde a
      # vigência é por linha, e o motivo de o parser da TIPI recusar uma carga
      # cuja vigência não deu para inferir.
      tipi_load_fixture(%{valid_from: nil, valid_from_basis: nil})

      assert {:error, :no_data_loaded} = Taxation.load_for(:tipi, @today)
    end
  end

  describe "load_for/2 — não ter dado e não ter aquela época são coisas diferentes" do
    test "sem carga nenhuma da fonte" do
      assert {:error, :no_data_loaded} = Taxation.load_for(:tipi, @today)
    end

    test "com cargas, mas nenhuma cobrindo a data" do
      # Responder 503 aqui mandaria o consumidor tentar de novo mais tarde para
      # sempre: não é indisponibilidade, é falta de cobertura.
      tipi_load_fixture(%{valid_from: ~D[2026-09-22]})

      assert {:error, {:no_edition_for, ~D[2020-01-01]}} =
               Taxation.load_for(:tipi, ~D[2020-01-01])
    end
  end

  describe "rate_for/2 — os três estados da alíquota" do
    setup do
      %{load: tipi_load_fixture()}
    end

    test "alíquota positiva", %{load: load} do
      tipi_entry_fixture(load, %{code: "22011000", rate: Decimal.new("2.60")})

      assert {:ok, %{tipi_entry: entry}} = Taxation.rate_for("22011000", @today)
      assert Decimal.equal?(entry.rate, "2.60")
      refute entry.not_taxed
    end

    test "NT não é zero", %{load: load} do
      # Zero é incidência com alíquota nula; `NT` é produto fora do campo de
      # incidência. Colapsar os dois apagaria uma distinção normativa.
      tipi_entry_fixture(load, %{code: "22019000", rate: nil, not_taxed: true})

      assert {:ok, %{tipi_entry: entry}} = Taxation.rate_for("22019000", @today)
      assert entry.rate == nil
      assert entry.not_taxed
    end

    test "posição sem alíquota própria não é alíquota zero", %{load: load} do
      # Um terço do capítulo 85 é assim: posições de agrupamento cuja alíquota
      # mora nos filhos. Devolver `0.0` aqui seria inventar norma.
      tipi_entry_fixture(load, %{code: "2201", rate: nil, not_taxed: false})

      assert {:ok, %{tipi_entry: entry}} = Taxation.rate_for("2201", @today)
      assert entry.rate == nil
      refute entry.not_taxed
    end

    test "aceita código com pontos", %{load: load} do
      tipi_entry_fixture(load, %{code: "22011000"})

      assert {:ok, %{tipi_entry: entry}} = Taxation.rate_for("2201.10.00", @today)
      assert entry.code == "22011000"
    end
  end

  describe "rate_for/2 — a ausência tem mais de uma forma" do
    test "código que não é código" do
      tipi_load_fixture()

      assert {:error, {:invalid_code, "abc"}} = Taxation.rate_for("abc", @today)
    end

    test "menos de dois dígitos não nomeia capítulo" do
      # Não existe NCM de um dígito — os níveis são 2, 4, 5, 6, 7 e 8 — e
      # `binary_part/3` estouraria ao tentar extrair o capítulo.
      load = tipi_load_fixture()
      tipi_entry_fixture(load)

      assert {:error, {:invalid_code, "5"}} = Taxation.rate_for("5", @today)
    end

    test "capítulo fora do recorte ingerido carrega o número do capítulo" do
      # O desfecho mais importante do módulo. 404 aqui afirmaria "este código
      # não tem IPI"; a verdade é "não sei" — e o corpo do 501 precisa dizer
      # *qual* capítulo para que o consumidor saiba o que esperar.
      load = tipi_load_fixture()
      tipi_entry_fixture(load, %{chapter: 22, code: "22011000"})

      assert {:error, {:chapter_not_ingested, 84}} = Taxation.rate_for("84011000", @today)
    end

    test "capítulo ingerido e código ausente dele é :not_found" do
      # Só dá para dizer "não existe" sobre um capítulo que foi carregado. Este
      # ramo nasce de divergência entre edições — código novo na NCM que a
      # edição da TIPI ainda não incorporou — e nenhum dado real de hoje o
      # produz.
      load = tipi_load_fixture()
      tipi_entry_fixture(load, %{chapter: 22, code: "22011000"})

      assert {:error, :not_found} = Taxation.rate_for("22029000", @today)
    end

    test "a cobertura é lida da edição resolvida, não da união das edições" do
      # Uma edição antiga que cobria o capítulo 84 não autoriza dizer
      # ":not_found" sobre o 84 na edição de hoje.
      antiga = tipi_load_fixture(%{valid_from: ~D[2023-01-01]})
      tipi_entry_fixture(antiga, %{chapter: 84, code: "84011000"})

      nova = tipi_load_fixture(%{valid_from: ~D[2026-09-22]})
      tipi_entry_fixture(nova, %{chapter: 22, code: "22011000"})

      assert {:error, {:chapter_not_ingested, 84}} = Taxation.rate_for("84011000", @today)
    end

    test "data anterior a toda edição" do
      load = tipi_load_fixture(%{valid_from: ~D[2026-09-22]})
      tipi_entry_fixture(load)

      assert {:error, {:no_edition_for, ~D[2020-01-01]}} =
               Taxation.rate_for("22011000", ~D[2020-01-01])
    end

    test "sem carga alguma" do
      assert {:error, :no_data_loaded} = Taxation.rate_for("22011000", @today)
    end
  end

  describe "rate_for/2 — a nomenclatura é enriquecimento, não dependência" do
    setup do
      load = tipi_load_fixture()
      tipi_entry_fixture(load, %{code: "22011000"})
      %{load: load}
    end

    test "sem carga de NCM a alíquota continua respondendo" do
      # A alíquota não depende da nomenclatura. Deixar o erro subir derrubaria a
      # resposta inteira por causa de um bloco opcional.
      assert {:ok, result} = Taxation.rate_for("22011000", @today)
      assert result.nomenclature == nil
      assert Decimal.equal?(result.tipi_entry.rate, "2.60")
    end

    test "código ausente da NCM devolve o bloco nulo" do
      ncm_load = completed_data_load_fixture(%{source: :ncm})
      ncm_code_fixture(ncm_load, %{code: "85165000"})

      assert {:ok, result} = Taxation.rate_for("22011000", @today)
      assert result.nomenclature == nil
    end

    test "com a NCM carregada traz a descrição e a edição dela" do
      ncm_load = completed_data_load_fixture(%{source: :ncm})

      ncm_code_fixture(ncm_load, %{
        code: "22011000",
        description: "- Águas minerais e águas gaseificadas"
      })

      assert {:ok, result} = Taxation.rate_for("22011000", @today)
      assert result.nomenclature.ncm_code.code == "22011000"
      assert result.nomenclature.data_load.id == ncm_load.id

      # A edição da nomenclatura é outra, e é por isso que ela vem com a
      # proveniência dela em vez de herdar a da TIPI.
      refute result.nomenclature.data_load.id == result.data_load.id
    end

    test "a nomenclatura é lida pela data pedida, não pela de hoje" do
      ncm_load = completed_data_load_fixture(%{source: :ncm})

      ncm_code_fixture(ncm_load, %{
        code: "22011000",
        valid_from: ~D[2020-01-01],
        valid_until: ~D[2024-12-31]
      })

      load = tipi_load_fixture(%{valid_from: ~D[2022-01-01]})
      tipi_entry_fixture(load, %{code: "22011000"})

      assert {:ok, no_prazo} = Taxation.rate_for("22011000", ~D[2023-05-10])
      assert no_prazo.nomenclature.ncm_code.code == "22011000"

      assert {:ok, depois} = Taxation.rate_for("22011000", @today)
      assert depois.nomenclature == nil
    end
  end

  describe "rate_for/2 — as notas que governam o capítulo" do
    setup do
      load = tipi_load_fixture()
      tipi_entry_fixture(load, %{chapter: 22, code: "22011000"})
      %{load: load}
    end

    test "vêm na ordem do documento", %{load: load} do
      tipi_note_fixture(load, %{kind: :chapter, number: "2", sequence: 2})
      tipi_note_fixture(load, %{kind: :chapter, number: "1", sequence: 1})
      tipi_note_fixture(load, %{kind: :complementary, number: "22-1", sequence: 3})

      assert {:ok, %{notes: notes}} = Taxation.rate_for("22011000", @today)
      assert Enum.map(notes, & &1.number) == ["1", "2", "22-1"]
    end

    test "o texto não vem na consulta", %{load: load} do
      # O `select` traz só o que a citação precisa. Sem ele viria o texto de
      # cada nota — parágrafos inteiros — para a resposta descartar.
      tipi_note_fixture(load, %{text: "um texto bem comprido que não deveria trafegar"})

      assert {:ok, %{notes: [note]}} = Taxation.rate_for("22011000", @today)
      assert note.text == nil
      assert note.number == "1"
    end

    test "a citação se monta com o que veio", %{load: load} do
      tipi_note_fixture(load, %{kind: :complementary, chapter: 22, number: "22-1"})

      assert {:ok, %{notes: [note]}} = Taxation.rate_for("22011000", @today)
      assert NcmClassifier.Taxation.TipiNote.citation(note) == "Capítulo 22, NC 22-1"
    end

    test "não traz notas de seção", %{load: load} do
      # Elas têm `chapter` nulo e ficam de fora do filtro por capítulo. É o
      # combinado: `tipi_entries` não guarda `section`, então o mapeamento
      # capítulo→seção espera o classificador.
      tipi_note_fixture(load, %{kind: :section, chapter: nil, section: "IV", number: "1"})
      tipi_note_fixture(load, %{kind: :chapter, chapter: 22, number: "1", sequence: 2})

      assert {:ok, %{notes: notes}} = Taxation.rate_for("22011000", @today)
      assert Enum.map(notes, & &1.kind) == [:chapter]
    end

    test "não traz notas de outro capítulo", %{load: load} do
      tipi_note_fixture(load, %{chapter: 85, number: "1"})
      tipi_note_fixture(load, %{chapter: 22, number: "1", sequence: 2})

      assert {:ok, %{notes: notes}} = Taxation.rate_for("22011000", @today)
      assert Enum.map(notes, & &1.chapter) == [22]
    end

    test "não traz notas de outra edição" do
      outra = tipi_load_fixture(%{valid_from: ~D[2023-01-01]})
      tipi_note_fixture(outra, %{chapter: 22, number: "1"})

      atual = tipi_load_fixture(%{valid_from: ~D[2026-09-22]})
      tipi_entry_fixture(atual, %{chapter: 22, code: "22011000"})

      assert {:ok, %{notes: []}} = Taxation.rate_for("22011000", @today)
    end

    test "capítulo sem notas devolve lista vazia" do
      assert {:ok, %{notes: []}} = Taxation.rate_for("22011000", @today)
    end
  end

  describe "rate_for/2 — os Ex-tarifários do código" do
    setup do
      load = tipi_load_fixture()

      tipi_entry_fixture(load, %{
        chapter: 22,
        code: "22011000",
        rate: Decimal.new("2.60"),
        sequence: 1
      })

      %{load: load}
    end

    test "um uso específico pode ser NT enquanto o código é tributado", %{load: load} do
      # O defeito que o bloco existe para fechar: `22011000` é tributado a 2,60%
      # e dois Ex-tarifários dele são `NT`. Responder só 2,60% é o mesmo erro das
      # NCs em outra roupa — um número confiante que uma norma mais específica
      # derruba.
      tipi_entry_fixture(load, %{
        chapter: 22,
        code: nil,
        parent_code: "22011000",
        description: "Ex 01 - Águas minerais naturais comercializadas em recipientes",
        rate: nil,
        not_taxed: true,
        sequence: 2
      })

      assert {:ok, result} = Taxation.rate_for("22011000", @today)

      assert Decimal.equal?(result.tipi_entry.rate, "2.60")
      assert [excecao] = result.exceptions
      assert excecao.not_taxed
      assert excecao.description =~ "Ex 01"
    end

    test "vêm na ordem do documento", %{load: load} do
      for {descricao, sequence} <- [{"Ex 02", 3}, {"Ex 01", 2}] do
        tipi_entry_fixture(load, %{
          chapter: 22,
          code: nil,
          parent_code: "22011000",
          description: descricao,
          rate: nil,
          not_taxed: true,
          sequence: sequence
        })
      end

      assert {:ok, %{exceptions: exceptions}} = Taxation.rate_for("22011000", @today)
      assert Enum.map(exceptions, & &1.description) == ["Ex 01", "Ex 02"]
    end

    test "não traz os de outro código", %{load: load} do
      tipi_entry_fixture(load, %{chapter: 22, code: "22019000", sequence: 2})

      tipi_entry_fixture(load, %{
        chapter: 22,
        code: nil,
        parent_code: "22019000",
        description: "Ex 01 - de outro código",
        rate: nil,
        not_taxed: true,
        sequence: 3
      })

      assert {:ok, %{exceptions: []}} = Taxation.rate_for("22011000", @today)
    end

    test "não traz os de outra edição" do
      antiga = tipi_load_fixture(%{valid_from: ~D[2023-01-01]})

      tipi_entry_fixture(antiga, %{
        chapter: 22,
        code: nil,
        parent_code: "22011000",
        description: "Ex 01 - revogado",
        rate: nil,
        not_taxed: true,
        sequence: 1
      })

      assert {:ok, %{exceptions: []}} = Taxation.rate_for("22011000", @today)
    end

    test "código sem Ex-tarifário devolve lista vazia" do
      assert {:ok, %{exceptions: []}} = Taxation.rate_for("22011000", @today)
    end
  end
end
