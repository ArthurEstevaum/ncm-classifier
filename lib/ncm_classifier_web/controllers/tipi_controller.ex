defmodule NcmClassifierWeb.TipiController do
  use NcmClassifierWeb, :controller

  action_fallback NcmClassifierWeb.FallbackController

  alias NcmClassifier.Taxation

  def show(conn, %{"code" => code} = params) do
    with {:ok, parsed_date} <- parse_date(params["date"]),
         {:ok, data} <- Taxation.rate_for(code, parsed_date) do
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
