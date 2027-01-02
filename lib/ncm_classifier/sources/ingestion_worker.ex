defmodule NcmClassifier.Sources.IngestionWorker do
  @moduledoc """
  Baixa, verifica e ingere uma fonte.

  Ao concluir uma carga **nova**, enfileira a indexação: ingerir não torna a carga
  buscável, e entre uma coisa e outra a busca ainda responde pela edição anterior.

  `unique` com chave na fonte porque o cron dispara NCM e TIPI separadamente, e o
  que se quer evitar é um tique empilhando em cima do anterior quando o download
  demora — não que uma fonte bloqueie a outra.
  """

  use Oban.Worker,
    queue: :ingestion,
    max_attempts: 3,
    unique: [
      period: {1, :hour},
      keys: [:source],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  require Logger

  alias NcmClassifier.Adapters.NcmHttp
  alias NcmClassifier.Adapters.TipiHttp
  alias NcmClassifier.Retrieval.IndexationWorker
  alias NcmClassifier.Sources
  alias NcmClassifier.Sources.Snapshot

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"source" => "ncm"}}) do
    with {:ok, %Snapshot{} = snapshot} <- NcmHttp.get_ncm_data(),
         {:ok, _data_load} <- Sources.ingest_ncm(snapshot) do
      enqueue_indexation()
    else
      failure -> classify(failure)
    end
  end

  def perform(%Oban.Job{args: %{"source" => "tipi"}}) do
    with {:ok, %Snapshot{} = snapshot} <- TipiHttp.get_tipi_data(),
         {:ok, _data_load} <- Sources.ingest_tipi(snapshot) do
      enqueue_indexation()
    else
      failure -> classify(failure)
    end
  end

  # Só depois de uma carga nova. `:already_loaded` não cria carga, então não há o
  # que indexar — e a varredura periódica confirmaria isso à toa.
  #
  # Falha ao enfileirar **não** derruba o job: a ingestão aconteceu, quinze mil
  # linhas estão no banco, e devolver erro faria o Oban repetir a *ingestão*, que
  # cairia em `:already_loaded` e nunca chegaria a reenfileirar. Quem cobre este
  # buraco é o cron da indexação, que é a razão de ele existir.
  defp enqueue_indexation do
    case %{} |> IndexationWorker.new() |> Oban.insert() do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.warning("""
        Carga ingerida mas indexação não foi enfileirada: #{inspect(reason)}. \
        A varredura periódica vai pegá-la.\
        """)

        :ok
    end
  end

  # A tabela de classificação é agnóstica de fonte: ela fala de falha de
  # transporte e de formato, não de NCM ou TIPI. Com duas cláusulas de
  # `perform/1` ela passou a existir duas vezes, então mora aqui.
  #
  # O critério: `:cancel` para o que não melhora com retentativa — endereço
  # errado, formato trocado, documento malformado. `{:error, _}` para o que é
  # transitório. E `{:ok, :already_loaded}` porque "nada a fazer" é sucesso, e
  # o valor fica registrado no job em vez de um `:ok` indistinguível de
  # "ingeriu quinze mil linhas".
  defp classify({:error, :already_loaded}), do: {:ok, :already_loaded}
  defp classify({:error, :url_not_found}), do: {:cancel, :url_not_found}
  defp classify({:error, :invalid_response_type}), do: {:cancel, :invalid_response_type}
  defp classify({:error, {:malformed_payload, _} = reason}), do: {:cancel, reason}
  defp classify({:error, {:malformed_docx, _} = reason}), do: {:cancel, reason}
  defp classify({:error, {:malformed_header, _, _} = reason}), do: {:cancel, reason}
  defp classify({:error, {:malformed_item, _, _} = reason}), do: {:cancel, reason}
  defp classify({:error, {:malformed_row, _, _, _} = reason}), do: {:cancel, reason}
  defp classify({:error, {:unexpected_row_shape, _, _, _} = reason}), do: {:cancel, reason}
  defp classify({:error, reason}), do: {:error, reason}
end
