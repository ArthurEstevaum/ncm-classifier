defmodule NcmClassifierWeb.NcmControllerTest do
  @moduledoc """
  Testa o **contrato público**: os nomes dos campos, o aninhamento e o status de
  cada desfecho. É a única camada em que a forma da resposta está sob teste — e
  ela é a parte que um cliente integra e que o `/compat` vai ter de espelhar.

  Também é aqui que a convenção semiaberta aparece pela última vez: o `upper`
  armazenado é o dia *seguinte* ao último dia de vigência, e a view tem que
  desfazer isso. Um erro de um dia na saída só é visível nestes testes.
  """

  use NcmClassifierWeb.ConnCase, async: true

  import NcmClassifier.SourcesFixtures

  @path "/api/v1/ncm"

  defp seed_code(attrs \\ %{}) do
    data_load = completed_data_load_fixture()
    {data_load, ncm_code_fixture(data_load, attrs)}
  end

  describe "GET /api/v1/ncm/:code — resposta completa" do
    test "devolve o código com a proveniência da edição que respondeu", %{conn: conn} do
      {data_load, _ncm_code} = seed_code()

      body = conn |> get("#{@path}/01012100") |> json_response(200)

      assert body == %{
               "code" => "01012100",
               "code_formatted" => "0101.21.00",
               "description" => "-- Reprodutores de raça pura",
               "valid_from" => "2022-04-01",
               "valid_until" => nil,
               "act" => %{"type" => "Res Gecex", "number" => 272, "year" => 2021},
               "source" => %{
                 "name" => "ncm",
                 "url" => data_load.source_url,
                 "declared_act" => "Resolução Gecex nº 948/2026",
                 "declared_valid_on" => "2026-12-23",
                 "downloaded_at" => DateTime.to_iso8601(data_load.downloaded_at)
               }
             }
    end

    test "o bloco source não é enfeite: ele nomeia a edição consultada", %{conn: conn} do
      # Se alguém trocar a resolução da carga atual, a resposta tem de acompanhar.
      data_load = completed_data_load_fixture(%{declared_act: "Resolução Gecex nº 999/2027"})
      ncm_code_fixture(data_load)

      body = conn |> get("#{@path}/01012100") |> json_response(200)

      assert body["source"]["declared_act"] == "Resolução Gecex nº 999/2027"
    end

    test "aceita o código pontuado como a fonte o publica", %{conn: conn} do
      seed_code()

      body = conn |> get("#{@path}/0101.21.00") |> json_response(200)

      assert body["code"] == "01012100"
    end
  end

  describe "GET /api/v1/ncm/:code — a vigência na saída" do
    test "vigência aberta sai como null, não como data sentinela", %{conn: conn} do
      seed_code(%{valid_until: nil})

      body = conn |> get("#{@path}/01012100") |> json_response(200)

      assert body["valid_until"] == nil
    end

    test "vigência fechada sai com o último dia inclusivo, não o dia seguinte", %{conn: conn} do
      # Guardado como `[2026-01-01, 2027-01-01)`. O cliente tem de ler
      # 2026-12-31, que é o último dia em que o código de fato vale.
      seed_code(%{valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31]})

      body = conn |> get("#{@path}/01012100?date=2026-06-01") |> json_response(200)

      assert body["valid_from"] == "2026-01-01"
      assert body["valid_until"] == "2026-12-31"
    end
  end

  describe "GET /api/v1/ncm/:code — o parâmetro date" do
    test "sem o parâmetro, responde pela vigência de hoje", %{conn: conn} do
      seed_code(%{valid_from: Date.add(Date.utc_today(), -1)})

      assert conn |> get("#{@path}/01012100") |> json_response(200)
    end

    test "numa data fora da vigência, 404", %{conn: conn} do
      seed_code(%{valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31]})

      assert conn |> get("#{@path}/01012100?date=2025-06-01") |> json_response(404)
    end

    test "no último dia de vigência ainda responde 200", %{conn: conn} do
      seed_code(%{valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31]})

      assert conn |> get("#{@path}/01012100?date=2026-12-31") |> json_response(200)
    end

    test "no dia seguinte ao fim da vigência, 404", %{conn: conn} do
      seed_code(%{valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31]})

      assert conn |> get("#{@path}/01012100?date=2027-01-01") |> json_response(404)
    end

    test "data fora do formato ISO 8601, 400", %{conn: conn} do
      seed_code()

      assert conn |> get("#{@path}/01012100?date=banana") |> json_response(400)
    end

    test "data inexistente no calendário, 400", %{conn: conn} do
      seed_code()

      assert conn |> get("#{@path}/01012100?date=2026-02-30") |> json_response(400)
    end

    test "data vazia é erro, não silenciosamente hoje", %{conn: conn} do
      seed_code()

      assert conn |> get("#{@path}/01012100?date=") |> json_response(400)
    end
  end

  describe "GET /api/v1/ncm/:code — os desfechos de erro são distintos" do
    test "código bem formado e ausente, 404", %{conn: conn} do
      seed_code()

      assert conn |> get("#{@path}/99999999") |> json_response(404)
    end

    test "código que não pode existir, 400", %{conn: conn} do
      # A distinção importa: 400 diz ao cliente que ele errou a chamada; 404 diz
      # que a chamada está certa e o produto é que não está na edição vigente.
      seed_code()

      assert conn |> get("#{@path}/01.X1") |> json_response(400)
    end

    test "sem nenhuma carga ingerida, 503", %{conn: conn} do
      # Nem 404 nem 500: o sistema está sem dado, o que é indisponibilidade.
      assert conn |> get("#{@path}/01012100") |> json_response(503)
    end
  end
end
