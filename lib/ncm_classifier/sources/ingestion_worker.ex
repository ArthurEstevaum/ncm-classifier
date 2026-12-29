defmodule NcmClassifier.Sources.IngestionWorker do
  use Oban.Worker, queue: :ingestion, max_attempts: 3

  alias NcmClassifier.Adapters.NcmHttp
  alias NcmClassifier.Adapters.TipiHttp
  alias NcmClassifier.Sources
  alias NcmClassifier.Sources.Snapshot

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"source" => "ncm"}}) do
    with {:ok, %Snapshot{} = snapshot} <- NcmHttp.get_ncm_data(),
         {:ok, _data_load} <- Sources.ingest_ncm(snapshot) do
      :ok
    else
      failure -> classify(failure)
    end
  end

  def perform(%Oban.Job{args: %{"source" => "tipi"}}) do
    with {:ok, %Snapshot{} = snapshot} <- TipiHttp.get_tipi_data(),
         {:ok, _data_load} <- Sources.ingest_tipi(snapshot) do
      :ok
    else
      failure -> classify(failure)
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
