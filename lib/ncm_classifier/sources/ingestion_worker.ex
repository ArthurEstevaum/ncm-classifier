defmodule NcmClassifier.Sources.IngestionWorker do
  use Oban.Worker, queue: :ingestion, max_attempts: 3

  alias NcmClassifier.Repo
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Sources.NcmParser

  @ncm_endpoint "https://portalunico.siscomex.gov.br/classif/api/publico/nomenclatura/download/json"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"source" => "ncm"}}) do
    request =
      Req.new(
        url: @ncm_endpoint,
        decode_body: false,
        receive_timeout: 60_000,
        retry: false,
        headers: [accept: "application/json"]
      )

    with {:ok, response} <- Req.get(request),
         :ok <- validate_response_status(response.status),
         :ok <- cancel_if_not_json_response(response.headers),
         {:ok, result} <- Jason.decode(response.body),
         {:ok, %{declared_act: declared_act, declared_valid_on: declared_valid_on}} <-
           NcmParser.parse_header(result) do
      byte_size = byte_size(response.body)
      checksum = :crypto.hash(:sha256, response.body) |> Base.encode16(case: :lower)
      downloaded_at = DateTime.utc_now()

      insert_init_data_load(%{
        payload: result,
        source: :ncm,
        source_url: @ncm_endpoint,
        byte_size: byte_size,
        checksum: checksum,
        downloaded_at: downloaded_at,
        declared_act: declared_act,
        declared_valid_on: declared_valid_on
      })
    else
      {:cancel, reason} -> {:cancel, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp insert_init_data_load(load_attrs) do
    case Repo.insert(DataLoad.init_changeset(load_attrs)) do
      {:ok, result} ->
        NcmParser.parse_rows(
          load_attrs.payload,
          result.id,
          DateTime.utc_now() |> DateTime.truncate(:second)
        )

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp cancel_if_not_json_response(%{"content-type" => ["application/json"]}), do: :ok

  defp cancel_if_not_json_response(%{"content-type" => ["application/json; charset=utf-8"]}),
    do: :ok

  defp cancel_if_not_json_response(_), do: {:cancel, :invalid_response_type}

  defp validate_response_status(200), do: :ok
  defp validate_response_status(404), do: {:cancel, :url_not_found}
  defp validate_response_status(_), do: {:error, :unexpected_response_status}
end
