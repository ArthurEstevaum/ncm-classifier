defmodule NcmClassifier.Sources.NcmParser do
  @moduledoc """
  Transforma o JSON público da NCM (Portal Único Siscomex) nas linhas de
  `NcmClassifier.Nomenclature.NcmCode`.

  Função pura: não faz HTTP nem toca no banco, para poder ser testada contra
  um fixture. Qualquer item malformado aborta a transformação inteira — carga
  parcial não vira verdade vigente.

  Este módulo é o único lugar que conhece o formato da fonte: o código com
  pontos, a data em `DD/MM/YYYY` e o sentinela `31/12/9999` para vigência sem
  fim. Cada fonte traz o seu, e nenhum deles vaza para o domínio.
  """

  alias NcmClassifier.DateRange
  alias NcmClassifier.Nomenclature.NcmCodeNormalizer

  @open_ended "31/12/9999"
  @declared_date ~r"(\d{2}/\d{2}/\d{4})"

  @doc """
  Decodifica os bytes baixados.

  Vive aqui, e não no adapter, porque "este arquivo é JSON" é um fato sobre o
  **formato da fonte** — a mesma categoria do código pontuado e do sentinela
  `31/12/9999`. O adapter faz transporte; o parser conhece o conteúdo.
  """
  @spec decode(binary()) :: {:ok, map()} | {:error, term()}
  def decode(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, payload} -> {:ok, payload}
      {:error, %Jason.DecodeError{}} -> {:error, {:malformed_payload, :not_json}}
    end
  end

  @doc """
  Extrai os campos de proveniência do cabeçalho do arquivo.

  O `Data_Ultima_Atualizacao_NCM` vem como `"Vigente em 23/12/2026"`; a data é
  extraída por regex em vez de prefixo fixo, porque o texto ao redor dela é
  redação da Receita e pode mudar sem aviso.
  """
  @spec parse_header(map()) :: {:ok, map()} | {:error, term()}
  def parse_header(%{"Ato" => act, "Data_Ultima_Atualizacao_NCM" => declared})
      when is_binary(act) and is_binary(declared) do
    with [_, raw_date] <- Regex.run(@declared_date, declared),
         {:ok, date} <- parse_date(raw_date, :declared_valid_on) do
      {:ok, %{declared_act: act, declared_valid_on: date}}
    else
      _ -> {:error, {:malformed_header, :declared_valid_on, declared}}
    end
  end

  def parse_header(payload) when is_map(payload),
    do: {:error, {:malformed_header, :missing_keys, Map.keys(payload)}}

  def parse_header(payload), do: {:error, {:malformed_header, :not_a_map, payload}}

  @doc """
  Transforma os itens do arquivo nas linhas prontas para `Repo.insert_all/3`.

  Recebe `data_load_id` e `now` porque as linhas já saem completas — o
  `insert_all` não preenche `timestamps` e não roda changeset. O mesmo `now`
  vale para a carga inteira.

  Para no primeiro item malformado e devolve `{:error, motivo}` com o código do
  item, para que a falha diga onde olhar.
  """
  @spec parse_rows(map(), pos_integer(), DateTime.t()) :: {:ok, [map()]} | {:error, term()}
  def parse_rows(%{"Nomenclaturas" => items}, data_load_id, now) when is_list(items) do
    items
    |> Enum.reduce_while([], fn item, acc ->
      case parse_item(item, data_load_id, now) do
        {:ok, row} -> {:cont, [row | acc]}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:error, reason} -> {:error, reason}
      rows -> {:ok, Enum.reverse(rows)}
    end
  end

  def parse_rows(_payload, _data_load_id, _now),
    do: {:error, {:malformed_payload, :missing_nomenclaturas}}

  defp parse_item(
         %{
           "Codigo" => code,
           "Descricao" => description,
           "Data_Inicio" => raw_start,
           "Data_Fim" => raw_end,
           "Tipo_Ato_Ini" => act_type,
           "Numero_Ato_Ini" => raw_number,
           "Ano_Ato_Ini" => raw_year
         } = item,
         data_load_id,
         now
       )
       when is_binary(code) and is_binary(description) and is_binary(act_type) do
    with {:ok, normalized_code} <- NcmCodeNormalizer.normalize_code(code),
         {:ok, valid_period} <- parse_period(raw_start, raw_end),
         {:ok, act_number} <- parse_integer(raw_number, :act_number),
         {:ok, act_year} <- parse_integer(raw_year, :act_year) do
      {:ok,
       %{
         data_load_id: data_load_id,
         code: normalized_code,
         description: description,
         valid_period: valid_period,
         act_type: act_type,
         act_number: act_number,
         act_year: act_year,
         payload: item,
         inserted_at: now,
         updated_at: now
       }}
    else
      {:error, reason} -> {:error, {:malformed_item, code, reason}}
    end
  end

  defp parse_item(item, _data_load_id, _now) when is_map(item),
    do: {:error, {:malformed_item, :missing_keys, Map.keys(item)}}

  defp parse_item(item, _data_load_id, _now),
    do: {:error, {:malformed_item, :not_a_map, item}}

  # A convenção de inclusividade mora no `Ecto.Type`, não aqui: o parser só
  # traduz o sentinela da fonte para `nil` e deixa o tipo montar o intervalo.
  defp parse_period(raw_start, raw_end) do
    with {:ok, start_date} <- parse_date(raw_start, :valid_from),
         {:ok, end_date} <- parse_end_date(raw_end) do
      case DateRange.cast({start_date, end_date}) do
        {:ok, period} -> {:ok, period}
        :error -> {:error, {:invalid_period, raw_start, raw_end}}
      end
    end
  end

  defp parse_end_date(@open_ended), do: {:ok, nil}
  defp parse_end_date(raw_end), do: parse_date(raw_end, :valid_until)

  defp parse_date(raw, field) when is_binary(raw) do
    with [raw_day, raw_month, raw_year] <- String.split(raw, "/"),
         {day, ""} <- Integer.parse(raw_day),
         {month, ""} <- Integer.parse(raw_month),
         {year, ""} <- Integer.parse(raw_year),
         {:ok, date} <- Date.new(year, month, day) do
      {:ok, date}
    else
      _ -> {:error, {:invalid_date, field, raw}}
    end
  end

  defp parse_date(raw, field), do: {:error, {:invalid_date, field, raw}}

  # A fonte entrega número e ano do ato como string (`"272"`, `"2021"`), e o
  # schema os declara inteiros. Como `insert_all` dumpa mas não casta, a
  # conversão precisa acontecer aqui.
  defp parse_integer(raw, field) when is_binary(raw) do
    case Integer.parse(raw) do
      {value, ""} -> {:ok, value}
      _ -> {:error, {:invalid_integer, field, raw}}
    end
  end

  defp parse_integer(value, _field) when is_integer(value), do: {:ok, value}
  defp parse_integer(raw, field), do: {:error, {:invalid_integer, field, raw}}
end
