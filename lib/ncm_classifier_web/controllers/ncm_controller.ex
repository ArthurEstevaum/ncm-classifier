defmodule NcmClassifierWeb.NcmController do
  use NcmClassifierWeb, :controller

  action_fallback NcmClassifierWeb.FallbackController

  alias NcmClassifier.Sources

  def show(conn, %{"code" => code} = params) do
    with {:ok, valid_on} <- parse_date(params["data"]),
         {:ok, data} <- Sources.get_ncm_code(code, valid_on) do
      render(conn, :show, data)
    end
  end

  defp parse_date(nil), do: {:ok, Date.utc_today()}

  defp parse_date(date) do
    case Date.from_iso8601(date) do
      {:ok, %Date{} = parsed_date} ->
        {:ok, parsed_date}

      {:error, _} ->
        {:error, :invalid_date}
    end
  end
end
