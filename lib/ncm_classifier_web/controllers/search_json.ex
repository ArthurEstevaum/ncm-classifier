defmodule NcmClassifierWeb.SearchJSON do
  @moduledoc """
  Mapeia a resposta da API pública de busca
  """

  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifierWeb.TipiJSON

  def show(%{results: results, query: query}) do
    %{
      query: query,
      unsupported: results.candidates == [],
      results: Enum.map(results.candidates, &candidate/1),
      sources: Enum.map(results.sources, &source/1)
    }
  end

  def candidate(%{
        code: code,
        code_formatted: code_formatted,
        description: description,
        path: path,
        chapter: chapter,
        score: score,
        matched_by: matched_by,
        notes: notes
      }) do
    %{
      code: code,
      code_formatted: code_formatted,
      description: description,
      path: path,
      chapter: chapter,
      score: score,
      matched_by: matched_by,
      notes: Enum.map(notes, &TipiJSON.note/1)
    }
  end

  def source(%DataLoad{
        source: source,
        source_url: source_url,
        declared_act: declared_act,
        valid_from: valid_from,
        valid_from_basis: valid_from_basis,
        valid_from_act: valid_from_act,
        downloaded_at: downloaded_at,
        indexed_at: indexed_at
      }) do
    %{
      name: source,
      url: source_url,
      declared_act: declared_act,
      valid_from: valid_from,
      valid_from_basis: valid_from_basis,
      valid_from_act: valid_from_act,
      downloaded_at: downloaded_at,
      indexed_at: indexed_at
    }
  end
end
