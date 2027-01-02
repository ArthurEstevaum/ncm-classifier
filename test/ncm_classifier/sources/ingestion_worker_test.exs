defmodule NcmClassifier.Sources.IngestionWorkerTest do
  @moduledoc """
  O worker tem um trabalho só: **traduzir falha de domínio para o vocabulário da
  fila**. Retentar o que é transitório, cancelar o que não melhora com
  retentativa, e reconhecer que "nada a fazer" é sucesso.

  Nada é mockado aqui. O `NcmHttp` roda inteiro — confere status, content-type,
  calcula o checksum dos bytes e parseia o cabeçalho; o que é falso é só a
  resposta HTTP, injetada dentro do Req. E `Sources` roda contra o banco, com o
  Sandbox revertendo. Mockar qualquer um dos dois deixaria a transação, a
  conclusão da carga e a idempotência sem cobertura.

  Usa `perform_job/2` em vez de `perform/1` por um motivo concreto: ele afirma
  que o retorno é um dos valores que o Oban reconhece. Um retorno fora do
  contrato — um `:cancel` pelado, por exemplo — é tratado pelo executor do Oban
  como **sucesso**, em silêncio. Aqui ele vira falha de teste.
  """

  use NcmClassifier.DataCase, async: true
  use Oban.Testing, repo: NcmClassifier.Repo

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Adapters.NcmHttp
  alias NcmClassifier.Adapters.TipiHttp
  alias NcmClassifier.Sources
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Retrieval.IndexationWorker
  alias NcmClassifier.Sources.IngestionWorker
  alias NcmClassifier.Nomenclature.NcmCode

  @args %{"source" => "ncm"}

  defp stub_json(payload) do
    body = Jason.encode!(payload)

    Req.Test.stub(NcmHttp, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, body)
    end)
  end

  defp stub_status(status) do
    Req.Test.stub(NcmHttp, fn conn -> Plug.Conn.send_resp(conn, status, "") end)
  end

  describe "ingestão bem-sucedida" do
    test "devolve :ok e deixa uma carga concluída com a contagem certa" do
      stub_json(ncm_payload([ncm_item(%{"Codigo" => "01"}), ncm_item(%{"Codigo" => "01.01"})]))

      assert :ok = perform_job(IngestionWorker, @args)

      assert {:ok, data_load} = Sources.current_load(:ncm)
      assert data_load.source == :ncm
      assert data_load.record_count == 2
      assert data_load.declared_act == "Resolução Gecex nº 948/2026"
      assert %DateTime{} = data_load.completed_at

      assert Repo.aggregate(NcmCode, :count) == 2
    end

    test "a proveniência vem do que foi baixado, não de constante no código" do
      stub_json(
        ncm_payload([ncm_item()], %{
          "Ato" => "Resolução Gecex nº 999/2027",
          "Data_Ultima_Atualizacao_NCM" => "Vigente em 02/01/2027"
        })
      )

      assert :ok = perform_job(IngestionWorker, @args)

      assert {:ok, data_load} = Sources.current_load(:ncm)
      assert data_load.declared_act == "Resolução Gecex nº 999/2027"
      assert data_load.declared_valid_on == ~D[2027-01-02]
      assert data_load.byte_size > 0
      assert String.length(data_load.checksum) == 64
    end
  end

  describe "nada a fazer é sucesso" do
    test "o mesmo arquivo duas vezes devolve {:ok, :already_loaded} e não duplica" do
      # O checksum vem dos bytes, então a reingestão exige servir o MESMO corpo.
      stub_json(ncm_payload())

      assert :ok = perform_job(IngestionWorker, @args)

      stub_json(ncm_payload())

      assert {:ok, :already_loaded} = perform_job(IngestionWorker, @args)

      assert Repo.aggregate(DataLoad, :count) == 1
      assert Repo.aggregate(NcmCode, :count) == 1
    end
  end

  describe "ingerir não é indexar" do
    test "carga nova enfileira a indexação" do
      # Entre ingerir e indexar existe uma janela em que a busca ainda responde
      # pela edição anterior. O elo fecha essa janela logo; o cron é a rede.
      stub_json(ncm_payload())

      assert :ok = perform_job(IngestionWorker, @args)

      assert_enqueued(worker: IndexationWorker)
    end

    test "carga repetida não enfileira nada" do
      # `:already_loaded` não cria carga, então não há o que indexar.
      stub_json(ncm_payload())
      assert :ok = perform_job(IngestionWorker, @args)

      Oban.drain_queue(queue: :ingestion)

      stub_json(ncm_payload())
      assert {:ok, :already_loaded} = perform_job(IngestionWorker, @args)

      refute_enqueued(worker: IndexationWorker)
    end

    test "falha de ingestão não enfileira indexação" do
      stub_status(404)

      assert {:cancel, :url_not_found} = perform_job(IngestionWorker, @args)

      refute_enqueued(worker: IndexationWorker)
    end

    test "a indexação enfileirada monta o corpus da carga" do
      # O elo inteiro, de ponta a ponta: ingere, drena a fila, e a carga fica
      # buscável.
      stub_json(ncm_payload([ncm_item(%{"Codigo" => "01"}), ncm_item(%{"Codigo" => "01.01"})]))

      assert :ok = perform_job(IngestionWorker, @args)
      assert %{success: 1} = Oban.drain_queue(queue: :ingestion)

      assert {:ok, data_load} = Sources.current_load(:ncm)
      assert %DateTime{} = Repo.get!(DataLoad, data_load.id).indexed_at
      assert Repo.aggregate(NcmClassifier.Retrieval.Chunk, :count) == 2
    end
  end

  describe "falhas que não melhoram com retentativa viram :cancel" do
    test "404 no endpoint" do
      stub_status(404)

      assert {:cancel, :url_not_found} = perform_job(IngestionWorker, @args)
    end

    test "resposta 200 que não é JSON" do
      Req.Test.stub(NcmHttp, fn conn -> Req.Test.html(conn, "<html>erro</html>") end)

      assert {:cancel, :invalid_response_type} = perform_job(IngestionWorker, @args)
    end

    test "corpo que se diz JSON mas não é" do
      # Content-type correto, bytes inválidos. Desde que o decode saiu do
      # adapter e virou trabalho do parser, este é um caminho próprio: o
      # transporte aprova e o formato reprova.
      Req.Test.stub(NcmHttp, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, "{isto não é json")
      end)

      assert {:cancel, {:malformed_payload, :not_json}} = perform_job(IngestionWorker, @args)

      assert Repo.aggregate(DataLoad, :count) == 0
    end

    test "cabeçalho sem o ato declarado" do
      stub_json(%{
        "Data_Ultima_Atualizacao_NCM" => "Vigente em 23/12/2026",
        "Nomenclaturas" => []
      })

      assert {:cancel, {:malformed_header, :missing_keys, _keys}} =
               perform_job(IngestionWorker, @args)
    end

    test "cabeçalho com data ilegível" do
      stub_json(ncm_payload([], %{"Data_Ultima_Atualizacao_NCM" => "sem data aqui"}))

      assert {:cancel, {:malformed_header, :declared_valid_on, "sem data aqui"}} =
               perform_job(IngestionWorker, @args)
    end

    test "item malformado, e o banco fica vazio" do
      stub_json(ncm_payload([ncm_item(%{"Codigo" => "01"}), ncm_item(%{"Codigo" => "01.X1"})]))

      assert {:cancel, {:malformed_item, "01.X1", {:invalid_code, "01.X1"}}} =
               perform_job(IngestionWorker, @args)

      # Amarra a classificação à atomicidade: "cancelado" tem que significar
      # "nada aconteceu", não apenas "o job parou".
      assert Repo.aggregate(DataLoad, :count) == 0
      assert Repo.aggregate(NcmCode, :count) == 0
    end
  end

  describe "falhas transitórias viram :error, para a fila retentar" do
    test "erro de transporte preserva o motivo real" do
      Req.Test.stub(NcmHttp, fn conn -> Req.Test.transport_error(conn, :timeout) end)

      assert {:error, %Req.TransportError{reason: :timeout}} =
               perform_job(IngestionWorker, @args)
    end

    test "status inesperado do servidor" do
      stub_status(503)

      assert {:error, :unexpected_response_status} = perform_job(IngestionWorker, @args)
    end
  end

  describe "fonte não suportada" do
    test "levanta, porque hoje cada fonte terá sua própria cláusula" do
      # Comportamento deliberado enquanto só existe a NCM: o crash é mais
      # informativo que um cancelamento arrumado. Este teste existe para que a
      # escolha fique registrada em vez de parecer descuido mais tarde.
      # `nesh` está no enum da fonte e é a próxima a existir, mas ainda não tem
      # cláusula. É o caso exato que este teste documenta.
      assert_raise FunctionClauseError, fn ->
        perform_job(IngestionWorker, %{"source" => "nesh"})
      end
    end
  end

  describe "fonte tipi" do
    @tipi_args %{"source" => "tipi"}
    @docx_type "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    defp stub_docx(body) do
      Req.Test.stub(TipiHttp, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type(@docx_type)
        |> Plug.Conn.send_resp(200, body)
      end)
    end

    test "ingere e conclui a carga" do
      stub_docx(tipi_docx())

      assert :ok = perform_job(IngestionWorker, @tipi_args)

      assert {:ok, data_load} = Sources.current_load(:tipi)
      assert data_load.declared_act == "Decreto nº 11.158, de 29 de julho de 2022"
      assert data_load.record_count > 0
    end

    test "a edição da TIPI não interfere na carga atual da NCM" do
      # As duas fontes convivem no mesmo histórico de cargas, e a resolução de
      # edição vigente é por fonte.
      stub_docx(tipi_docx())
      assert :ok = perform_job(IngestionWorker, @tipi_args)

      assert {:ok, _tipi} = Sources.current_load(:tipi)
      assert Sources.current_load(:ncm) == {:error, :no_data_loaded}
    end

    test "o mesmo arquivo duas vezes é nada a fazer" do
      body = tipi_docx()

      stub_docx(body)
      assert :ok = perform_job(IngestionWorker, @tipi_args)

      stub_docx(body)
      assert {:ok, :already_loaded} = perform_job(IngestionWorker, @tipi_args)

      assert Repo.aggregate(DataLoad, :count) == 1
    end

    test "resposta que não é docx é cancelada" do
      Req.Test.stub(TipiHttp, fn conn -> Req.Test.html(conn, "<html/>") end)

      assert {:cancel, :invalid_response_type} = perform_job(IngestionWorker, @tipi_args)
    end

    test "bytes que não abrem como zip são cancelados" do
      # Content-type correto, conteúdo inválido — o transporte aprova e o
      # formato reprova, como no caso do JSON quebrado da NCM.
      stub_docx("isto não é um docx")

      assert {:cancel, {:malformed_docx, _}} = perform_job(IngestionWorker, @tipi_args)

      assert Repo.aggregate(DataLoad, :count) == 0
    end

    test "timeout é retentável" do
      Req.Test.stub(TipiHttp, fn conn -> Req.Test.transport_error(conn, :timeout) end)

      assert {:error, %Req.TransportError{reason: :timeout}} =
               perform_job(IngestionWorker, @tipi_args)
    end
  end
end
