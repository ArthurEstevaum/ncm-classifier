defmodule NcmClassifierWeb.SearchControllerTest do
  @moduledoc """
  O contrato público da busca.

  Dois desfechos aqui existem para não serem confundidos com outra coisa: "não
  achei" é **200 com `unsupported: true`**, porque a consulta foi processada e
  "não sei" é uma resposta; e "não tenho corpus" é 503, porque aí não houve
  procura nenhuma.

  E a resposta **não traz alíquota**. Ela depende de o código estar certo, e aqui
  são palpites ordenados.
  """

  use NcmClassifierWeb.ConnCase, async: true

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Retrieval

  @path "/api/v1/search"

  defp seed_corpus(_context) do
    ncm = completed_data_load_fixture(%{source: :ncm})
    ncm_code_fixture(ncm, %{code: "85", description: "Máquinas e aparelhos elétricos"})

    ncm_code_fixture(ncm, %{
      code: "85165000",
      description: "-- Fornos de micro-ondas",
      payload: %{"Codigo" => "8516.50.00"}
    })

    {:ok, ncm} = Retrieval.index_load(ncm)

    tipi = tipi_load_fixture()
    tipi_note_fixture(tipi, %{kind: :chapter, chapter: 85, number: "1", sequence: 1})
    {:ok, tipi} = Retrieval.index_load(tipi)

    %{ncm: ncm, tipi: tipi}
  end

  describe "POST /api/v1/search — resposta completa" do
    setup :seed_corpus

    test "devolve candidatos com a justificativa e as edições", %{conn: conn, ncm: ncm} do
      body = conn |> post(@path, %{"query" => "forno de micro-ondas"}) |> json_response(200)

      assert body["query"] == "forno de micro-ondas"
      assert body["unsupported"] == false

      primeiro = hd(body["results"])

      assert primeiro["code"] == "85165000"
      assert primeiro["code_formatted"] == "8516.50.00"
      assert primeiro["description"] == "-- Fornos de micro-ondas"
      assert primeiro["path"] =~ "Máquinas e aparelhos elétricos > Fornos de micro-ondas"
      assert primeiro["chapter"] == 85
      assert primeiro["matched_by"] == ["fts"]

      assert primeiro["notes"] == [
               %{"citation" => "Capítulo 85, Nota 1", "kind" => "chapter"}
             ]

      assert [ncm_source, tipi_source] =
               Enum.sort_by(body["sources"], & &1["name"])

      assert ncm_source["name"] == "ncm"
      assert ncm_source["url"] == ncm.source_url
      assert ncm_source["indexed_at"] != nil

      assert tipi_source["valid_from"] == "2026-09-22"
      assert tipi_source["valid_from_basis"] == "inferred"
    end

    test "não devolve alíquota", %{conn: conn} do
      # A separação entre "pode ser isto" e "isto custa tanto" é do contrato, não
      # da documentação: pendurar um número numa premissa incerta é a forma exata
      # do erro que o projeto existe para não repetir.
      body = conn |> post(@path, %{"query" => "forno de micro-ondas"}) |> json_response(200)

      refute Map.has_key?(hd(body["results"]), "rate")
      refute Map.has_key?(hd(body["results"]), "not_taxed")
    end

    test "nota nunca aparece como candidato", %{conn: conn} do
      body = conn |> post(@path, %{"query" => "forno de micro-ondas"}) |> json_response(200)

      assert Enum.all?(body["results"], &(&1["code"] != nil))
    end

    test "o `indexed_at` diz de quando é o corpus, não só de quando é a edição",
         %{conn: conn} do
      body = conn |> post(@path, %{"query" => "forno de micro-ondas"}) |> json_response(200)

      assert Enum.all?(body["sources"], &(&1["downloaded_at"] != nil))
      assert Enum.all?(body["sources"], &(&1["indexed_at"] != nil))
    end
  end

  describe "POST /api/v1/search — o limite" do
    setup :seed_corpus

    test "é opcional", %{conn: conn} do
      assert conn |> post(@path, %{"query" => "micro-ondas"}) |> json_response(200)
    end

    test "respeitado quando vem", %{conn: conn} do
      body = conn |> post(@path, %{"query" => "micro-ondas", "limit" => 1}) |> json_response(200)

      assert length(body["results"]) == 1
    end

    test "fora da faixa é 400", %{conn: conn} do
      for limite <- [0, 51, -1] do
        body =
          conn
          |> post(@path, %{"query" => "micro-ondas", "limit" => limite})
          |> json_response(400)

        assert body["reason"] == "invalid_limit"
      end
    end

    test "string não é número", %{conn: conn} do
      # Em Elixir `"10" < 1` é `false` pela ordem de termos, então sem a guarda de
      # tipo a string passaria pela validação e quebraria na consulta.
      body =
        conn |> post(@path, %{"query" => "micro-ondas", "limit" => "10"}) |> json_response(400)

      assert body["reason"] == "invalid_limit"
    end
  end

  describe "POST /api/v1/search — não achar é uma resposta" do
    setup :seed_corpus

    test "sem resultado é 200 com unsupported", %{conn: conn} do
      # 404 aqui confundiria ausência de resultado com ausência de recurso.
      body = conn |> post(@path, %{"query" => "submarino nuclear"}) |> json_response(200)

      assert body["unsupported"] == true
      assert body["results"] == []
    end

    test "e ainda diz contra qual edição não achou", %{conn: conn, ncm: ncm} do
      # Saber que a busca rodou contra a edição de dezembro é informação, mesmo
      # quando o resultado é "não sei".
      body = conn |> post(@path, %{"query" => "submarino nuclear"}) |> json_response(200)

      assert Enum.any?(body["sources"], &(&1["url"] == ncm.source_url))
    end
  end

  describe "POST /api/v1/search — consulta inválida" do
    setup :seed_corpus

    test "vazia, só espaço e só pontuação são 400", %{conn: conn} do
      # `""` e `"   "` e `"!!!"` não têm termo que a busca possa usar. Quem decide
      # isso é a mesma tokenização que a busca aplica, não um `trim` paralelo.
      for consulta <- ["", "   ", "!!!", "---"] do
        body = conn |> post(@path, %{"query" => consulta}) |> json_response(400)
        assert body["reason"] == "empty_query"
      end
    end

    test "tipo errado é 400, não 500", %{conn: conn} do
      # `candidates/2` tem `when is_binary(query)`; sem a cláusula de recusa isso
      # vira `FunctionClauseError`.
      for consulta <- [123, nil, true] do
        body = conn |> post(@path, %{"query" => consulta}) |> json_response(400)
        assert body["reason"] == "empty_query"
      end
    end

    test "requisição sem query é 400 com motivo", %{conn: conn} do
      body = conn |> post(@path, %{"limit" => 5}) |> json_response(400)

      assert body["reason"] == "empty_query"
    end
  end

  describe "POST /api/v1/search — sem corpus" do
    test "nada indexado é 503, não resposta vazia", %{conn: conn} do
      # "Procurei e não achei" e "não tenho onde procurar" são verdades
      # diferentes, e só a segunda é indisponibilidade.
      body = conn |> post(@path, %{"query" => "forno de micro-ondas"}) |> json_response(503)

      assert body["reason"] == "no_index"
    end

    test "carga ingerida e não indexada ainda é 503", %{conn: conn} do
      load = completed_data_load_fixture(%{source: :ncm})
      ncm_code_fixture(load, %{code: "85165000", description: "-- Fornos de micro-ondas"})

      assert conn |> post(@path, %{"query" => "forno"}) |> json_response(503)
    end
  end
end
