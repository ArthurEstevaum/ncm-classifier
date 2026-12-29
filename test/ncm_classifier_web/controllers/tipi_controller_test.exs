defmodule NcmClassifierWeb.TipiControllerTest do
  @moduledoc """
  O **contrato público** da alíquota: nomes de campo, aninhamento e o status de
  cada desfecho.

  É a única camada em que a forma da resposta está sob teste, e a única em que os
  dois 404 aparecem lado a lado — "este código não está na edição" e "não tenho
  edição dessa época" dividem o status e dizem coisas opostas. Se o `reason` não
  os separar, o cliente não tem como.
  """

  use NcmClassifierWeb.ConnCase, async: true

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  @path "/api/v1/ipi"

  defp seed(attrs \\ %{}) do
    data_load = tipi_load_fixture()
    {data_load, tipi_entry_fixture(data_load, attrs)}
  end

  describe "GET /api/v1/ipi/:code — resposta completa" do
    test "devolve a alíquota com a proveniência da edição que respondeu", %{conn: conn} do
      {data_load, _entry} = seed()

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body == %{
               "code" => "22011000",
               "description" => "-Águas minerais e águas gaseificadas",
               "chapter" => 22,
               "rate" => %{
                 "kind" => "percent",
                 "percent" => "2.60",
                 "subject_to_complementary_notes" => false
               },
               "source" => %{
                 "name" => "tipi",
                 "url" => data_load.source_url,
                 "declared_act" => "Decreto nº 11.158, de 29 de julho de 2022",
                 "valid_from" => "2026-09-22",
                 "valid_from_basis" => "inferred",
                 "valid_from_act" =>
                   "Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026",
                 "downloaded_at" => DateTime.to_iso8601(data_load.downloaded_at),
                 "checksum" => data_load.checksum
               },
               "nomenclature" => nil,
               "notes" => [],
               "exceptions" => []
             }
    end

    test "a alíquota sai como string, com a precisão publicada", %{conn: conn} do
      # `2.60` como número viraria `2.6` e perderia o zero que a fonte publicou,
      # além de abrir a porta para aritmética binária sobre alíquota.
      seed(%{rate: Decimal.new("2.60")})

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["rate"]["percent"] == "2.60"
    end

    test "a vigência inferida diz de qual ato saiu", %{conn: conn} do
      seed()

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["source"]["valid_from_basis"] == "inferred"
      assert body["source"]["valid_from_act"] =~ "Ato Declaratório Executivo RFB nº 5"
    end
  end

  describe "GET /api/v1/ipi/:code — os três estados da alíquota" do
    test "alíquota positiva", %{conn: conn} do
      seed(%{rate: Decimal.new("2.60")})

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["rate"]["kind"] == "percent"
      assert body["rate"]["percent"] == "2.60"
    end

    test "NT não vira zero", %{conn: conn} do
      seed(%{rate: nil, not_taxed: true})

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["rate"]["kind"] == "not_taxed"
      assert body["rate"]["percent"] == nil
    end

    test "posição sem alíquota própria não vira zero", %{conn: conn} do
      seed(%{code: "2201", rate: nil, not_taxed: false})

      body = conn |> get("#{@path}/2201") |> json_response(200)

      assert body["rate"]["kind"] == "none"
      assert body["rate"]["percent"] == nil
    end
  end

  describe "GET /api/v1/ipi/:code — o que impede a resposta de ser confiante demais" do
    test "avisa quando há Nota Complementar no capítulo", %{conn: conn} do
      {load, _entry} = seed()
      tipi_note_fixture(load, %{kind: :complementary, chapter: 22, number: "22-1"})

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["rate"]["subject_to_complementary_notes"] == true
    end

    test "não avisa quando só há notas de classificação", %{conn: conn} do
      {load, _entry} = seed()
      tipi_note_fixture(load, %{kind: :chapter, chapter: 22, number: "1"})

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["rate"]["subject_to_complementary_notes"] == false
    end

    test "mostra os Ex-tarifários, que podem ser NT com o código tributado", %{conn: conn} do
      {load, _entry} = seed(%{rate: Decimal.new("2.60")})

      tipi_entry_fixture(load, %{
        code: nil,
        parent_code: "22011000",
        description: "Ex 01 - Águas minerais naturais comercializadas em recipientes",
        rate: nil,
        not_taxed: true,
        sequence: 2
      })

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["rate"]["percent"] == "2.60"

      assert body["exceptions"] == [
               %{
                 "description" =>
                   "Ex 01 - Águas minerais naturais comercializadas em recipientes",
                 "rate" => %{"kind" => "not_taxed", "percent" => nil}
               }
             ]
    end

    test "cita as notas do capítulo em vez de despejar o texto", %{conn: conn} do
      {load, _entry} = seed()
      tipi_note_fixture(load, %{kind: :chapter, chapter: 22, number: "1", sequence: 1})

      tipi_note_fixture(load, %{
        kind: :complementary,
        chapter: 22,
        number: "22-1",
        sequence: 2
      })

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["notes"] == [
               %{"citation" => "Capítulo 22, Nota 1", "kind" => "chapter"},
               %{"citation" => "Capítulo 22, NC 22-1", "kind" => "complementary"}
             ]
    end
  end

  describe "GET /api/v1/ipi/:code — a nomenclatura" do
    test "vem com a edição dela, que é outra", %{conn: conn} do
      {tipi_load, _entry} = seed()
      ncm_load = completed_data_load_fixture(%{source: :ncm})
      ncm_code_fixture(ncm_load, %{code: "22011000"})

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["nomenclature"]["code"] == "22011000"
      assert body["nomenclature"]["source"]["name"] == "ncm"

      # Duas fontes, duas proveniências. Herdar a da TIPI seria afirmar que ela
      # publicou a descrição da NCM.
      refute body["nomenclature"]["source"]["url"] == body["source"]["url"]
      assert body["source"]["url"] == tipi_load.source_url
      assert body["nomenclature"]["source"]["url"] == ncm_load.source_url
    end

    test "vem nula sem derrubar a alíquota quando a NCM não está carregada", %{conn: conn} do
      seed()

      body = conn |> get("#{@path}/22011000") |> json_response(200)

      assert body["nomenclature"] == nil
      assert body["rate"]["percent"] == "2.60"
    end
  end

  describe "GET /api/v1/ipi/:code — o parâmetro date" do
    test "sem o parâmetro, responde pela edição de hoje", %{conn: conn} do
      seed()

      assert conn |> get("#{@path}/22011000") |> json_response(200)
    end

    test "data fora do formato ISO 8601, 400", %{conn: conn} do
      seed()

      assert conn |> get("#{@path}/22011000?date=banana") |> json_response(400)
    end

    test "data vazia é erro, não silenciosamente hoje", %{conn: conn} do
      seed()

      assert conn |> get("#{@path}/22011000?date=") |> json_response(400)
    end
  end

  describe "GET /api/v1/ipi/:code — os desfechos de erro são distintos" do
    test "código que não pode existir, 400", %{conn: conn} do
      seed()

      assert conn |> get("#{@path}/01.X1") |> json_response(400)
    end

    test "código ausente de um capítulo que está carregado, 404", %{conn: conn} do
      seed()

      body = conn |> get("#{@path}/22029000") |> json_response(404)

      refute body["reason"] == "no_edition_for_date"
    end

    test "capítulo fora do recorte ingerido, 501 com o número do capítulo", %{conn: conn} do
      # Nem 404 nem 200: 404 afirmaria "este código não tem IPI" e a verdade é
      # "não sei". O capítulo no corpo é o que permite ao cliente saber o que
      # esperar em vez de concluir que o produto é isento.
      seed()

      body = conn |> get("#{@path}/84011000") |> json_response(501)

      assert body["reason"] == "chapter_not_ingested"
      assert body["chapter"] == 84
    end

    test "data anterior a toda edição, 404 distinguível do código ausente", %{conn: conn} do
      # Os dois 404 dizem coisas opostas e dividem o status. Sem o `reason` o
      # cliente não tem como saber se muda o código ou muda a data.
      seed()

      body = conn |> get("#{@path}/22011000?date=2020-01-01") |> json_response(404)

      assert body["reason"] == "no_edition_for_date"
      assert body["date"] == "2020-01-01"
    end

    test "sem nenhuma carga da TIPI, 503", %{conn: conn} do
      # Indisponibilidade, não ausência do produto: o sistema está sem dado.
      assert conn |> get("#{@path}/22011000") |> json_response(503)
    end

    test "com carga de NCM mas nenhuma da TIPI, ainda 503", %{conn: conn} do
      # A sonda de existência é por fonte. Contar a carga da NCM faria o serviço
      # responder como se tivesse a tabela de IPI.
      ncm_load = completed_data_load_fixture(%{source: :ncm})
      ncm_code_fixture(ncm_load, %{code: "22011000"})

      assert conn |> get("#{@path}/22011000") |> json_response(503)
    end
  end
end
