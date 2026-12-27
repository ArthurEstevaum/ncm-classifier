defmodule NcmClassifier.Sources.IngestionWorker do
  use Oban.Worker, queue: :ingestion, max_attempts: 3

  alias NcmClassifier.Adapters.NcmHttp
  alias NcmClassifier.Sources
  alias NcmClassifier.Sources.Snapshot

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"source" => "ncm"}}) do
    with {:ok, %Snapshot{} = snapshot} <- NcmHttp.get_ncm_data(),
         {:ok, _data_load} <- Sources.ingest_ncm(snapshot) do
      :ok
    else
      {:error, :already_loaded} -> {:ok, :already_loaded}
      {:error, :url_not_found} -> {:cancel, :url_not_found}
      {:error, :invalid_response_type} -> {:cancel, :invalid_response_type}
      {:error, {:malformed_header, _, _} = reason} -> {:cancel, reason}
      {:error, {:malformed_payload, _} = reason} -> {:cancel, reason}
      {:error, {:malformed_item, _, _} = reason} -> {:cancel, reason}
      {:error, reason} -> {:error, reason}
    end
  end
end
