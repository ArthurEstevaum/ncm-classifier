defmodule NcmClassifier.Adapters.NcmHttp do
  alias NcmClassifier.Sources.NcmParser
  alias NcmClassifier.Sources.Snapshot

  @ncm_endpoint "https://portalunico.siscomex.gov.br/classif/api/publico/nomenclatura/download/json"

  @spec get_ncm_data() :: {:ok, Snapshot.t()} | {:error, term()}
  def get_ncm_data() do
    with {:ok, response} <- Req.get(create_request()),
         :ok <- validate_response_status(response.status),
         :ok <- cancel_if_not_json_response(response.headers),
         {:ok, result} <- Jason.decode(response.body),
         {:ok, %{declared_act: declared_act, declared_valid_on: declared_valid_on}} <-
           NcmParser.parse_header(result) do
      byte_size = byte_size(response.body)
      checksum = :crypto.hash(:sha256, response.body) |> Base.encode16(case: :lower)
      downloaded_at = DateTime.utc_now()

      {:ok,
       %Snapshot{
         byte_size: byte_size,
         checksum: checksum,
         downloaded_at: downloaded_at,
         declared_act: declared_act,
         declared_valid_on: declared_valid_on,
         payload: result,
         source: :ncm,
         source_url: @ncm_endpoint
       }}
    end
  end

  # As opções são mescláveis por configuração para que o teste possa injetar
  # `plug: {Req.Test, __MODULE__}` sem que o alvo da chamada deixe de ser
  # estático.
  defp create_request() do
    [
      url: @ncm_endpoint,
      decode_body: false,
      receive_timeout: 60_000,
      retry: false,
      headers: [accept: "application/json"]
    ]
    |> Keyword.merge(Application.get_env(:ncm_classifier, :ncm_req_options, []))
    |> Req.new()
  end

  defp cancel_if_not_json_response(%{"content-type" => ["application/json"]}), do: :ok

  defp cancel_if_not_json_response(%{"content-type" => ["application/json; charset=utf-8"]}),
    do: :ok

  defp cancel_if_not_json_response(_), do: {:error, :invalid_response_type}

  defp validate_response_status(200), do: :ok
  defp validate_response_status(404), do: {:error, :url_not_found}
  defp validate_response_status(_), do: {:error, :unexpected_response_status}
end
