defmodule NcmClassifier.Nomenclature.NcmCodeNormalizer do
  def normalize_code(code) do
    normalized = String.replace(code, ".", "")

    if normalized != "" and String.match?(normalized, ~r/^\d+$/) do
      {:ok, normalized}
    else
      {:error, {:invalid_code, code}}
    end
  end
end
