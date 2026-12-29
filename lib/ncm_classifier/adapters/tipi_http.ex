defmodule NcmClassifier.Adapters.TipiHttp do
  @moduledoc """
  Baixa o DOCX da TIPI da Receita Federal.

  Mesmo contrato do `NcmClassifier.Adapters.NcmHttp`: faz HTTP, confere que o
  servidor devolveu o que foi pedido, e carimba o download. Não abre o zip e não
  interpreta o conteúdo — isso é do `NcmClassifier.Sources.TipiParser`.

  Uma peculiaridade do gov.br para este arquivo: **`HEAD` responde 403**, só
  `GET` funciona. Qualquer verificação de disponibilidade tem que ser `GET`.
  """

  alias NcmClassifier.Sources.Snapshot

  @tipi_endpoint "https://www.gov.br/receitafederal/pt-br/acesso-a-informacao/legislacao/documentos-e-arquivos/tipi.docx"
  @docx_type "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

  @spec get_tipi_data() :: {:ok, Snapshot.t()} | {:error, term()}
  def get_tipi_data() do
    with {:ok, response} <- Req.get(create_request()),
         :ok <- validate_response_status(response.status),
         :ok <- validate_content_type(response.headers) do
      {:ok,
       %Snapshot{
         source: :tipi,
         source_url: @tipi_endpoint,
         body: response.body,
         byte_size: byte_size(response.body),
         checksum: :crypto.hash(:sha256, response.body) |> Base.encode16(case: :lower),
         downloaded_at: DateTime.utc_now()
       }}
    end
  end

  defp create_request() do
    [
      url: @tipi_endpoint,
      decode_body: false,
      receive_timeout: 120_000,
      retry: false,
      headers: [accept: @docx_type]
    ]
    |> Keyword.merge(Application.get_env(:ncm_classifier, :tipi_req_options, []))
    |> Req.new()
  end

  defp validate_content_type(%{"content-type" => [type | _]}) do
    if String.starts_with?(type, @docx_type),
      do: :ok,
      else: {:error, :invalid_response_type}
  end

  defp validate_content_type(_headers), do: {:error, :invalid_response_type}

  defp validate_response_status(200), do: :ok
  defp validate_response_status(404), do: {:error, :url_not_found}
  defp validate_response_status(_), do: {:error, :unexpected_response_status}
end
