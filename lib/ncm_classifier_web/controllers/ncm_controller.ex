defmodule NcmClassifierWeb.NcmController do
  use NcmClassifierWeb, :controller

  action_fallback NcmClassifierWeb.FallbackController

  alias NcmClassifier.Sources

  def show(conn, %{"code" => code}) do
    with {:ok, data} <- Sources.get_ncm_code(code, Date.utc_today()) do
      render(conn, :show, data)
    end
  end
end
