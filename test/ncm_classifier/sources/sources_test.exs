defmodule NcmClassifier.SourcesTest do
  use NcmClassifier.DataCase, async: true

  alias NcmClassifier.Nomenclature.NcmCode
  alias NcmClassifier.Sources
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Taxation.TipiEntry
  alias NcmClassifier.Taxation.TipiNote

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  @previous_datetime ~U[2026-12-01 07:35:42Z]
  @current_datetime ~U[2026-12-26 07:35:42Z]

  @today_date ~D[2025-01-01]
  @future_date ~D[2028-01-01]

  describe "current_load/1" do
    test "Quando há uma carga completa no sistema, devolve {:ok, carga}" do
      data_load = completed_data_load_fixture()

      assert Sources.current_load(:ncm) == {:ok, data_load}
    end

    test "Quando há duas ou mais cargas completas no sistema, devolve a mais recente" do
      current_data_load = completed_data_load_fixture(%{downloaded_at: @current_datetime})
      completed_data_load_fixture(%{downloaded_at: @previous_datetime})

      assert Sources.current_load(:ncm) == {:ok, current_data_load}
    end

    test "A ordenação usa downloaded_at, não completed_at" do
      # Cenário de reprocessamento: um arquivo antigo reingerido hoje fica com
      # `completed_at` mais novo, mas continua sendo a edição antiga. Quem
      # decide qual edição vige é a fonte, não o nosso agendamento.
      completed_data_load_fixture(%{
        downloaded_at: @previous_datetime,
        completed_at: @current_datetime
      })

      current_data_load =
        completed_data_load_fixture(%{
          downloaded_at: @current_datetime,
          completed_at: @previous_datetime
        })

      assert Sources.current_load(:ncm) == {:ok, current_data_load}
    end

    test "Quando a única carga completa é de outra fonte, devolve {:error, :no_data_loaded}" do
      completed_data_load_fixture(%{source: :tipi})

      assert Sources.current_load(:ncm) == {:error, :no_data_loaded}
    end

    test "Quando não há nenhuma carga carregada no sistema, devolve {:error, :no_data_loaded}" do
      assert Sources.current_load(:ncm) == {:error, :no_data_loaded}
    end

    test "Quando não existe nenhuma carga completa no sistema, devolve {:error, :no_data_loaded}" do
      data_load_fixture()
      data_load_fixture()

      assert Sources.current_load(:ncm) == {:error, :no_data_loaded}
    end
  end

  describe "get_ncm_code/2" do
    test "Quando um código inexistente é passado, devolve {:error, :not_found}" do
      load = completed_data_load_fixture()
      ncm_code_fixture(load)

      assert Sources.get_ncm_code("00000", @today_date) == {:error, :not_found}
    end

    test "Quando um código inválido é passado devolve {:error, {:invalid_code, code}}" do
      load = completed_data_load_fixture()
      ncm_code_fixture(load)

      assert Sources.get_ncm_code("ncm_code", @today_date) ==
               {:error, {:invalid_code, "ncm_code"}}
    end

    test "Quando o código não está em vigência devolve {:error, :not_found}" do
      data_load = completed_data_load_fixture()
      ncm_code = ncm_code_fixture(data_load, valid_from: @future_date)

      assert Sources.get_ncm_code(ncm_code.code, @today_date) == {:error, :not_found}
    end

    test "Quando a vigência do código já expirou devole {:error, :not_found}" do
      data_load = completed_data_load_fixture()

      ncm_code =
        ncm_code_fixture(data_load,
          valid_from: Date.add(@today_date, -30),
          valid_until: Date.add(@today_date, -15)
        )

      assert Sources.get_ncm_code(ncm_code.code, @today_date) == {:error, :not_found}
    end

    test "Quando o código é válido e vigente no período informado devolve {:ok, %{ncm_code, data_load}" do
      data_load = completed_data_load_fixture()
      # valid from yesterday
      ncm_code = ncm_code_fixture(data_load, code: "0102", valid_from: Date.add(@today_date, -1))

      assert Sources.get_ncm_code(ncm_code.code, @today_date) ==
               {:ok, %{ncm_code: ncm_code, data_load: data_load}}
    end

    test "No último dia de vigência o código ainda é encontrado" do
      # A fonte dá fim inclusivo e o range é armazenado semiaberto. Sem o dia
      # somado no `cast/1`, este teste é o único que falha — os demais ficam
      # longe demais da fronteira para enxergar um erro de um dia.
      data_load = completed_data_load_fixture()
      ncm_code = ncm_code_fixture(data_load, valid_until: @today_date)

      assert {:ok, %{ncm_code: ^ncm_code}} = Sources.get_ncm_code(ncm_code.code, @today_date)
    end

    test "No dia seguinte ao fim da vigência o código não é mais encontrado" do
      data_load = completed_data_load_fixture()
      ncm_code = ncm_code_fixture(data_load, valid_until: Date.add(@today_date, -1))

      assert Sources.get_ncm_code(ncm_code.code, @today_date) == {:error, :not_found}
    end

    test "Quando o código existe em duas cargas, responde pela edição vigente" do
      previous_load = completed_data_load_fixture(%{downloaded_at: @previous_datetime})
      current_load = completed_data_load_fixture(%{downloaded_at: @current_datetime})

      ncm_code_fixture(previous_load, description: "descrição revogada")
      current_code = ncm_code_fixture(current_load, description: "descrição vigente")

      assert {:ok, %{ncm_code: found, data_load: load}} =
               Sources.get_ncm_code(current_code.code, @today_date)

      assert found.description == "descrição vigente"
      assert load.id == current_load.id
    end

    test "Um código que só existe na carga antiga não é encontrado" do
      previous_load = completed_data_load_fixture(%{downloaded_at: @previous_datetime})
      completed_data_load_fixture(%{downloaded_at: @current_datetime})

      extinct_code = ncm_code_fixture(previous_load, code: "22042100")

      assert Sources.get_ncm_code(extinct_code.code, @today_date) == {:error, :not_found}
    end

    test "Quando não há carga completa, devolve {:error, :no_data_loaded}" do
      assert Sources.get_ncm_code("01012100", @today_date) == {:error, :no_data_loaded}
    end

    test "Aceita o código pontuado como a fonte o publica" do
      data_load = completed_data_load_fixture()
      ncm_code = ncm_code_fixture(data_load, code: "01012100")

      assert {:ok, %{ncm_code: ^ncm_code}} = Sources.get_ncm_code("0101.21.00", @today_date)
    end
  end

  describe "ingest_ncm/1" do
    test "Grava a carga e as linhas, e conclui com a contagem batendo" do
      snapshot =
        snapshot_fixture(items: [ncm_item(%{"Codigo" => "01"}), ncm_item(%{"Codigo" => "01.01"})])

      assert {:ok, data_load} = Sources.ingest_ncm(snapshot)

      assert data_load.source == :ncm
      assert data_load.checksum == snapshot.checksum

      # A proveniência não vem do snapshot — ele só carrega bytes. Ela é
      # derivada do cabeçalho do arquivo pelo parser, e esta asserção é o que
      # prova que a derivação aconteceu.
      assert data_load.declared_act == "Resolução Gecex nº 948/2026"
      assert data_load.declared_valid_on == ~D[2026-12-23]
      assert data_load.record_count == 2
      assert %DateTime{} = data_load.completed_at

      # O `record_count` é a soma que o código fez dos lotes; o `aggregate` é o
      # que de fato está na tabela. Divergirem significa que um lote não entrou.
      assert Repo.aggregate(NcmCode, :count) == 2
    end

    test "A carga recém-concluída passa a ser a carga atual" do
      assert {:ok, data_load} = Sources.ingest_ncm(snapshot_fixture())

      assert Sources.current_load(:ncm) == {:ok, data_load}
    end

    test "Ingerir uma carga já existente não insere no banco e devolve {:error, :already_loaded}" do
      snapshot = snapshot_fixture()

      assert {:ok, _data_load} = Sources.ingest_ncm(snapshot)
      assert Sources.ingest_ncm(snapshot) == {:error, :already_loaded}

      assert Repo.aggregate(DataLoad, :count) == 1
      assert Repo.aggregate(NcmCode, :count) == 1
    end

    test "Um item malformado aborta a ingestão inteira: nem carga nem linhas" do
      snapshot =
        snapshot_fixture(items: [ncm_item(%{"Codigo" => "01"}), ncm_item(%{"Codigo" => "01.X1"})])

      assert {:error, {:malformed_item, "01.X1", {:invalid_code, "01.X1"}}} =
               Sources.ingest_ncm(snapshot)

      # A carga já tinha sido inserida quando o parse falhou. Zero aqui é o que
      # prova que a transação a reverteu.
      assert Repo.aggregate(DataLoad, :count) == 0
      assert Repo.aggregate(NcmCode, :count) == 0
    end

    test "Falha durante a gravação também reverte as linhas já escritas" do
      # Dois itens com o mesmo código e a mesma vigência violam a exclusion
      # constraint — a falha acontece dentro do `insert_all`, depois de a carga
      # existir e com linhas a caminho. Exceção dentro do `transact` reverte e
      # re-levanta, por isso é `assert_raise` e não `{:error, _}`.
      snapshot = snapshot_fixture(items: [ncm_item(), ncm_item()])

      assert_raise Postgrex.Error, fn -> Sources.ingest_ncm(snapshot) end

      assert Repo.aggregate(DataLoad, :count) == 0
      assert Repo.aggregate(NcmCode, :count) == 0
    end

    test "Grava mais linhas do que cabem num único statement" do
      # São 10 colunas por linha e o Postgres aceita 65.535 parâmetros por
      # statement, então a partir de 6.554 linhas um `insert_all` único falha.
      # É esta contagem que prova que o fatiamento é necessário, e não apenas
      # que o laço existe.
      count = 7_000
      items = for i <- 1..count, do: ncm_item(%{"Codigo" => Integer.to_string(1_000_000 + i)})

      assert {:ok, data_load} = Sources.ingest_ncm(snapshot_fixture(items: items))

      assert data_load.record_count == count
      assert Repo.aggregate(NcmCode, :count) == count
    end
  end

  describe "ingest_tipi/1" do
    test "Grava os lançamentos dos capítulos no escopo e conclui a carga" do
      assert {:ok, data_load} = Sources.ingest_tipi(tipi_snapshot_fixture())

      assert data_load.source == :tipi
      assert data_load.declared_act == "Decreto nº 11.158, de 29 de julho de 2022"
      assert %DateTime{} = data_load.completed_at
      assert data_load.record_count == Repo.aggregate(TipiEntry, :count)
    end

    test "A TIPI não declara vigência, então declared_valid_on fica nulo" do
      # Assimetria real entre fontes: o JSON da NCM diz "Vigente em 23/12/2026";
      # o DOCX da TIPI não diz nada sobre qual edição ele é.
      assert {:ok, data_load} = Sources.ingest_tipi(tipi_snapshot_fixture())

      assert data_load.declared_valid_on == nil
      assert data_load.amending_acts != nil
    end

    test "Traduz os três estados da alíquota para as duas colunas" do
      rows = [
        {"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"},
        {"2201", "posição", ""},
        {"2201.10.00", "com alíquota", "2,6"},
        {"2201.90.00", "não tributado", "NT"}
      ]

      assert {:ok, load} = Sources.ingest_tipi(tipi_snapshot_fixture(chapters: [{22, rows}]))

      entries =
        Repo.all(from e in TipiEntry, where: e.data_load_id == ^load.id, order_by: e.sequence)

      assert [position, rated, not_taxed] = entries

      assert position.rate == nil and position.not_taxed == false
      assert Decimal.equal?(rated.rate, Decimal.new("2.6")) and rated.not_taxed == false
      assert not_taxed.rate == nil and not_taxed.not_taxed == true
    end

    test "Enumera a sequência na ordem do documento" do
      assert {:ok, load} = Sources.ingest_tipi(tipi_snapshot_fixture())

      sequences =
        Repo.all(from e in TipiEntry, where: e.data_load_id == ^load.id, select: e.sequence)

      assert Enum.sort(sequences) == Enum.to_list(1..length(sequences))
    end

    test "Ingerir a mesma edição de novo devolve {:error, :already_loaded}" do
      snapshot = tipi_snapshot_fixture()

      assert {:ok, _} = Sources.ingest_tipi(snapshot)
      assert Sources.ingest_tipi(snapshot) == {:error, :already_loaded}

      assert Repo.aggregate(DataLoad, :count) == 1
    end

    test "Documento malformado aborta: nem carga nem lançamentos" do
      snapshot = tipi_snapshot_fixture(body: "isto não é um docx")

      assert {:error, {:malformed_docx, _}} = Sources.ingest_tipi(snapshot)

      assert Repo.aggregate(DataLoad, :count) == 0
      assert Repo.aggregate(TipiEntry, :count) == 0
    end

    test "Uma linha malformada aborta a ingestão inteira" do
      rows = [{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"2201.10.00", "x", "kPa"}]

      assert {:error, {:malformed_row, 22, _, {:invalid_rate, "kPa"}}} =
               Sources.ingest_tipi(tipi_snapshot_fixture(chapters: [{22, rows}]))

      assert Repo.aggregate(DataLoad, :count) == 0
    end
  end

  describe "ingest_tipi/1 — as notas" do
    defp with_notes(chapter, blocks) do
      tipi_snapshot_fixture(
        chapters: [],
        extra_body:
          paragraph("Capítulo #{chapter}") <>
            Enum.map_join(blocks, &paragraph/1) <>
            rate_table([{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"#{chapter}01", "x", "5"}])
      )
    end

    test "grava as notas junto com os lançamentos, na mesma carga" do
      snapshot =
        with_notes(22, ["Notas.", "1.-O presente Capítulo não compreende: a)água do mar."])

      assert {:ok, load} = Sources.ingest_tipi(snapshot)

      entries = Repo.aggregate(from(e in TipiEntry, where: e.data_load_id == ^load.id), :count)
      notes = Repo.aggregate(from(n in TipiNote, where: n.data_load_id == ^load.id), :count)

      assert entries == 1
      assert notes == 1

      # `record_count` é o total que a carga produziu, nas duas tabelas. Se as
      # duas somas divergirem, alguma escrita não aterrissou.
      assert load.record_count == entries + notes
    end

    test "a nota chega com a citação montável" do
      snapshot = with_notes(22, ["Notas.", "1.-Uma regra qualquer."])

      assert {:ok, load} = Sources.ingest_tipi(snapshot)

      note = Repo.one(from n in TipiNote, where: n.data_load_id == ^load.id)

      assert note.kind == :chapter
      assert note.chapter == 22
      assert note.number == "1"
      assert TipiNote.citation(note) == "Capítulo 22, Nota 1"
    end

    test "nota de seção é gravada sem capítulo" do
      snapshot =
        tipi_snapshot_fixture(
          chapters: [],
          extra_body:
            paragraph("Seção IV") <>
              paragraph("Notas.") <>
              paragraph("1.-Regra de seção.") <>
              paragraph("Capítulo 22") <>
              rate_table([{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"2201", "x", "5"}])
        )

      assert {:ok, load} = Sources.ingest_tipi(snapshot)

      note = Repo.one(from n in TipiNote, where: n.data_load_id == ^load.id)

      assert note.kind == :section
      assert note.section == "IV"
      assert note.chapter == nil
      assert TipiNote.citation(note) == "Seção IV, Nota 1"
    end

    test "as notas são de todos os capítulos, não só dos que têm alíquota" do
      # As alíquotas são parciais por escopo; as notas são completas, porque
      # metade do valor de uma nota está no que ela aponta — a exclusão
      # "água do mar (posição 25.01)" só resolve se a nota do 25 existir.
      snapshot =
        tipi_snapshot_fixture(
          chapters: [],
          extra_body:
            paragraph("Capítulo 25") <>
              paragraph("Notas.") <>
              paragraph("1.-Regra do capítulo 25, fora do escopo de alíquotas.") <>
              rate_table([{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"2501", "Sal", "0"}])
        )

      assert {:ok, load} = Sources.ingest_tipi(snapshot)

      # 25 não está em @tipi_chapters, então não há lançamento...
      assert Repo.aggregate(from(e in TipiEntry, where: e.data_load_id == ^load.id), :count) == 0

      # ...mas a nota dele está lá.
      assert [%{chapter: 25}] = Repo.all(from n in TipiNote, where: n.data_load_id == ^load.id)
    end

    test "notas com a mesma citação e textos diferentes abortam a ingestão" do
      snapshot = with_notes(22, ["Notas.", "1.-Uma coisa.", "Notas.", "1.-Outra coisa."])

      assert {:error, {:conflicting_notes, _}} = Sources.ingest_tipi(snapshot)

      assert Repo.aggregate(DataLoad, :count) == 0
      assert Repo.aggregate(TipiNote, :count) == 0
    end
  end
end
