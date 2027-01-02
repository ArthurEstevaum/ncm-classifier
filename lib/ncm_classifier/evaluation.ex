defmodule NcmClassifier.Evaluation do
  @moduledoc """
  Mede a recuperação contra um conjunto de casos com gabarito.

  ## Por que existe antes dos embeddings

  "O embedding melhorou a busca" é uma frase sem conteúdo enquanto não houver um
  número anterior. Este módulo produz esse número para **qualquer** recuperador —
  a função de busca é argumento — para que a comparação seja entre duas medições
  e não entre uma medição e uma impressão.

  ## As duas formas de acertar

  Classificação de NCM não é acerto binário. Se o gabarito é `09012100` e a busca
  devolveu `090121`, o pai dele, isso não é o mesmo tipo de erro que devolver
  `85166000`: a vizinhança está certa e falta o último nível.

  Por isso há duas medidas:

    * **`recall`** — o código exato apareceu entre os `k` primeiros
    * **`ancestor_recall`** — o código exato **ou um ancestral dele** apareceu

  O crédito é assimétrico de propósito. Ancestral conta; descendente não. Quem
  pergunta por uma posição e recebe um item específico recebeu uma afirmação mais
  forte do que a fonte autoriza, e isso é erro, não aproximação.

  ## MRR

  Média do inverso da posição do acerto: 1,0 se veio em primeiro, 0,5 em segundo,
  0 se não veio. Diferente do recall, ele distingue "achou em primeiro" de "achou
  em décimo" — que é a diferença entre um sistema usável e um que obriga a ler
  dez resultados.
  """

  alias NcmClassifier.Nomenclature.{CodePath, NcmCodeNormalizer}

  @default_ks [1, 3, 5, 10]

  @type scenario :: %{
          id: String.t(),
          query: String.t(),
          expected_code: String.t(),
          expected_notes: [String.t()],
          source: String.t() | nil,
          comment: String.t() | nil
        }

  @type outcome :: %{
          scenario: scenario(),
          retrieved: [map()],
          rank: pos_integer() | nil,
          ancestor_rank: pos_integer() | nil,
          note_rank: pos_integer() | nil
        }

  @doc """
  Lê o conjunto de um arquivo JSON e normaliza os códigos.

  Aborta no primeiro caso malformado em vez de pular — um gabarito incompleto
  mede a coisa errada em silêncio, que é pior do que não medir. Mesma convenção
  dos parsers.

  O código esperado passa pelo mesmo normalizador da ingestão, então o arquivo
  pode trazer a forma pontuada, que é como as Soluções de Consulta o escrevem.
  """
  @spec load_scenarios(Path.t()) :: {:ok, [scenario()]} | {:error, term()}
  def load_scenarios(path) do
    with {:ok, body} <- File.read(path),
         {:ok, raw} <- Jason.decode(body) do
      parse_scenarios(raw)
    else
      {:error, %Jason.DecodeError{} = error} -> {:error, {:malformed_json, error}}
      {:error, reason} -> {:error, {:unreadable_scenarios, path, reason}}
    end
  end

  defp parse_scenarios(raw) when is_list(raw) do
    Enum.reduce_while(raw, {:ok, []}, fn item, {:ok, acc} ->
      case parse_scenario(item) do
        {:ok, scenario} -> {:cont, {:ok, [scenario | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, scenarios} -> {:ok, Enum.reverse(scenarios)}
      error -> error
    end
  end

  defp parse_scenarios(_raw), do: {:error, {:malformed_scenarios, :expected_a_list}}

  defp parse_scenario(%{"id" => id, "query" => query, "expected_code" => code} = item)
       when is_binary(id) and is_binary(query) and byte_size(query) > 0 do
    case NcmCodeNormalizer.normalize_code(code) do
      {:ok, normalized} ->
        {:ok,
         %{
           id: id,
           query: query,
           expected_code: normalized,
           expected_notes: Map.get(item, "expected_notes", []),
           source: Map.get(item, "source"),
           comment: Map.get(item, "comment")
         }}

      {:error, _reason} ->
        {:error, {:malformed_scenario, id, {:invalid_code, code}}}
    end
  end

  defp parse_scenario(%{} = item),
    do: {:error, {:malformed_scenario, Map.get(item, "id"), :missing_required_fields}}

  defp parse_scenario(item), do: {:error, {:malformed_scenario, nil, {:not_an_object, item}}}

  @doc """
  Roda a busca de cada cenário e devolve um desfecho por cenário.

  A função de busca recebe a consulta e devolve resultados na ordem do
  ranqueamento. É o único ponto de variação entre experimentos.
  """
  @spec run([scenario()], (String.t() -> [map()])) :: [outcome()]
  def run(scenarios, search_fun) when is_function(search_fun, 1) do
    Enum.map(scenarios, fn scenario ->
      outcome(scenario, search_fun.(scenario.query))
    end)
  end

  @doc """
  O desfecho de um cenário, dados os resultados já ranqueados. Função pura.
  """
  @spec outcome(scenario(), [map()]) :: outcome()
  def outcome(scenario, retrieved) do
    codes = Enum.map(retrieved, &Map.get(&1, :code))
    citations = Enum.map(retrieved, &Map.get(&1, :citation))

    %{
      scenario: scenario,
      retrieved: retrieved,
      rank: rank_of(codes, &(&1 == scenario.expected_code)),
      ancestor_rank: rank_of(codes, &ancestor_of?(&1, scenario.expected_code)),
      note_rank: note_rank(citations, scenario.expected_notes)
    }
  end

  @doc """
  As métricas agregadas dos desfechos.
  """
  @spec metrics([outcome()], [pos_integer()]) :: map()
  def metrics(outcomes, ks \\ @default_ks) do
    %{
      scenarios: length(outcomes),
      recall: recall_curve(outcomes, ks, & &1.rank),
      ancestor_recall: recall_curve(outcomes, ks, & &1.ancestor_rank),
      note_recall: note_recall_curve(outcomes, ks),
      mrr: mrr(outcomes)
    }
  end

  defp recall_curve([], ks, _rank_fun), do: Map.new(ks, &{&1, 0.0})

  defp recall_curve(outcomes, ks, rank_fun) do
    total = length(outcomes)

    Map.new(ks, fn k ->
      hits = Enum.count(outcomes, fn outcome -> within?(rank_fun.(outcome), k) end)
      {k, hits / total}
    end)
  end

  # Só entram no denominador os cenários que declaram nota esperada: medir
  # cobertura de nota sobre casos que não a declaram diluiria o número com zeros
  # que não significam erro.
  defp note_recall_curve(outcomes, ks) do
    declaram = Enum.filter(outcomes, &(&1.scenario.expected_notes != []))

    if declaram == [] do
      nil
    else
      recall_curve(declaram, ks, & &1.note_rank)
    end
  end

  defp mrr([]), do: 0.0

  defp mrr(outcomes) do
    sum =
      Enum.reduce(outcomes, 0.0, fn
        %{rank: nil}, acc -> acc
        %{rank: rank}, acc -> acc + 1 / rank
      end)

    sum / length(outcomes)
  end

  defp within?(nil, _k), do: false
  defp within?(rank, k), do: rank <= k

  # Posição 1-based do primeiro resultado que satisfaz o predicado.
  defp rank_of(codes, predicate) do
    codes
    |> Enum.with_index(1)
    |> Enum.find_value(fn
      {nil, _position} -> nil
      {code, position} -> if predicate.(code), do: position
    end)
  end

  # Ancestral é prefixo **num nível que a NCM publica**: `0901` é ancestral de
  # `09012100`, e `0` não é — nem como string, porque código de um dígito não
  # existe. Checar o nível deixa a métrica correta por si, em vez de depender de o
  # recuperador só devolver código de verdade.
  #
  # A igualdade entra também: senão um acerto exato apareceria como falha de
  # vizinhança.
  defp ancestor_of?(code, expected) do
    code == expected or
      (byte_size(code) in CodePath.levels() and byte_size(code) < byte_size(expected) and
         String.starts_with?(expected, code))
  end

  defp note_rank(_citations, []), do: nil

  defp note_rank(citations, expected_notes) do
    citations
    |> Enum.with_index(1)
    |> Enum.find_value(fn {citation, position} ->
      if citation in expected_notes, do: position
    end)
  end
end
