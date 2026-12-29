defmodule NcmClassifier.Adapters.NcmHttp do
  @moduledoc """
  Baixa a tabela NCM do Portal Único Siscomex.

  Faz HTTP e nada mais: busca, confere que o servidor devolveu o que foi pedido,
  e carimba o download com checksum, tamanho e instante. **Não decodifica o JSON
  e não interpreta o conteúdo** — isso é trabalho do parser, que é quem conhece o
  formato da fonte.

  O checksum é calculado sobre os bytes crus, por isso `decode_body: false`: um
  mapa reserializado não reproduz os bytes originais, e a idempotência da
  ingestão depende de o checksum ser estável.
  """

  alias NcmClassifier.Sources.Snapshot

  @ncm_endpoint "https://portalunico.siscomex.gov.br/classif/api/publico/nomenclatura/download/json"

  @spec get_ncm_data() :: {:ok, Snapshot.t()} | {:error, term()}
  def get_ncm_data() do
    with {:ok, response} <- Req.get(create_request()),
         :ok <- validate_response_status(response.status),
         :ok <- validate_content_type(response.headers) do
      {:ok,
       %Snapshot{
         source: :ncm,
         source_url: @ncm_endpoint,
         body: response.body,
         byte_size: byte_size(response.body),
         checksum: :crypto.hash(:sha256, response.body) |> Base.encode16(case: :lower),
         downloaded_at: DateTime.utc_now()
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

  defp validate_content_type(%{"content-type" => [type | _]}) do
    if String.starts_with?(type, "application/json"),
      do: :ok,
      else: {:error, :invalid_response_type}
  end

  defp validate_content_type(_headers), do: {:error, :invalid_response_type}

  defp validate_response_status(200), do: :ok
  defp validate_response_status(404), do: {:error, :url_not_found}
  defp validate_response_status(_), do: {:error, :unexpected_response_status}
end
