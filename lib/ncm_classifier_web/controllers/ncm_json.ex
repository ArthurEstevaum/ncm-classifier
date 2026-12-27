defmodule NcmClassifierWeb.NcmJSON do
  @moduledoc """
  Serializa um código NCM para a resposta pública da API.

  Este módulo é a fronteira entre o armazenamento e o contrato: os schemas do
  Ecto podem mudar de forma sem que a resposta mude, e vice-versa. É também o
  único lugar que decide nomes de campo e aninhamento.
  """

  alias NcmClassifier.DateRange

  @doc """
  Um código NCM como a edição vigente da fonte o descreve.

  O bloco `source` não é enfeite: ele diz **de qual edição** a resposta saiu,
  para que quem consome possa conferir a afirmação contra o ato citado.
  """
  def show(%{ncm_code: ncm_code, data_load: data_load}) do
    {valid_from, valid_until} = DateRange.to_bounds(ncm_code.valid_period)

    %{
      code: ncm_code.code,
      code_formatted: ncm_code.payload["Codigo"],
      description: ncm_code.description,
      valid_from: valid_from,
      valid_until: valid_until,
      act: %{
        type: ncm_code.act_type,
        number: ncm_code.act_number,
        year: ncm_code.act_year
      },
      source: %{
        name: data_load.source,
        url: data_load.source_url,
        declared_act: data_load.declared_act,
        declared_valid_on: data_load.declared_valid_on,
        downloaded_at: data_load.downloaded_at
      }
    }
  end
end
