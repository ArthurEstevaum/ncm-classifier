defmodule NcmClassifierWeb.FallbackController do
  use NcmClassifierWeb, :controller

  require Logger

  @impl true
  def call(conn, {:error, {:invalid_code, _}}) do
    conn |> put_status(:bad_request) |> json(%{error: "Provided code is not valid"})
  end

  def call(conn, {:error, :invalid_date}) do
    conn |> put_status(:bad_request) |> json(%{error: "Provided date is invalid"})
  end

  def call(conn, {:error, :not_found}) do
    conn |> put_status(:not_found) |> json(%{error: "Wanted resource was not found."})
  end

  def call(conn, {:error, :no_data_loaded}) do
    conn |> put_status(:service_unavailable) |> json(%{error: "Service has no data loaded"})
  end

  def call(conn, {:error, {:no_edition_for, date}}) do
    conn
    |> put_status(:not_found)
    |> json(%{
      error: "No source edition covers the requested date",
      reason: "no_edition_for_date",
      date: date
    })
  end

  def call(conn, {:error, {:chapter_not_ingested, chapter}}) do
    conn
    |> put_status(:not_implemented)
    |> json(%{
      error: "This chapter has not been ingested",
      reason: "chapter_not_ingested",
      chapter: chapter
    })
  end

  def call(conn, {:error, :no_index}) do
    conn
    |> put_status(:service_unavailable)
    |> json(%{
      error: "Service has no data indexed for search",
      reason: "no_index"
    })
  end

  def call(conn, {:error, :empty_query}) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "The query cannot be empty", reason: "empty_query"})
  end

  def call(conn, {:error, :invalid_limit}) do
    conn
    |> put_status(:bad_request)
    |> json(%{
      error: "The limit should be a number more or equal than 1 and equal or less than 50",
      reason: "invalid_limit"
    })
  end

  def call(conn, {:error, reason}) do
    Logger.log(:error, "#{inspect(reason)}")
    conn |> put_status(:internal_server_error) |> json(%{error: "Unknown error"})
  end
end
