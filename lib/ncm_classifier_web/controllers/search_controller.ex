defmodule NcmClassifierWeb.SearchController do
  @moduledoc """
  Candidatos a classificação para uma descrição de produto.

  Devolve **candidatos**, não classificação: nenhum modelo decide nada aqui, e o
  nome diz isso para não prometer o que não se entrega. Cada candidato vem com as
  notas que governam o capítulo dele, e a resposta diz de quais edições foi
  montada.

  Não devolve alíquota. Ela depende de o código estar certo, e aqui são palpites
  ordenados — pendurar um número específico numa premissa incerta é a forma exata
  do erro que este projeto existe para não repetir. Quem escolheu um código chama
  `/ipi`.
  """

  use NcmClassifierWeb, :controller

  action_fallback NcmClassifierWeb.FallbackController

  alias NcmClassifier.Retrieval

  @default_limit 10
  @max_limit 50

  def show(conn, %{"query" => query} = params) do
    with :ok <- validate_query(query),
         {:ok, limit} <- parse_limit(params["limit"]),
         {:ok, results} <- Retrieval.candidates(query, limit: limit) do
      render(conn, :show, %{results: results, query: query})
    end
  end

  # Requisição sem `query` nenhuma. Sem esta cláusula o Phoenix levanta
  # `ActionClauseError`, que ele próprio mapeia para 400 — mas sem `reason` no
  # corpo, e num app só de JSON isso quebra a uniformidade do contrato: todo 400
  # daqui carrega um motivo legível por máquina.
  def show(_conn, _params), do: {:error, :empty_query}

  # Guard responde "que forma tem isto"; corpo responde "o que tem dentro".
  # `String.trim/1` não entra em guard porque guards admitem só um conjunto
  # fechado de funções, garantidamente puras e sem alocação — mas o teste nunca
  # precisou estar num guard.
  #
  # E o teste é o `or_query/1`, a **mesma tokenização que a busca usa**: ele
  # recusa `""`, `"   "` e `"!!!"`, que é exatamente o que a busca não teria como
  # usar. Um `trim` aprovaria `"!!!"` e mandaria para o contexto uma consulta sem
  # termo nenhum.
  defp validate_query(query) when is_binary(query) do
    case Retrieval.or_query(query) do
      "" -> {:error, :empty_query}
      _terms -> :ok
    end
  end

  # JSON aceita `{"query": 123}` e `{"query": null}`, e `candidates/2` tem
  # `when is_binary(query)` — sem esta cláusula isso vira `FunctionClauseError` e
  # 500 em vez de 400.
  defp validate_query(_query), do: {:error, :empty_query}

  # Padrão e validação na mesma função de propósito. Separados, existe um estado
  # em que `limit` já tem valor e ainda não foi julgado — e foi ali que um padrão
  # de `0` entrou e fez toda requisição sem limite virar 400.
  defp parse_limit(nil), do: {:ok, @default_limit}

  # `in 1..@max_limit` já implica inteiro: o `Kernel.in/2` com faixa literal
  # expande para `is_integer(x) and x >= 1 and x <= 50`. Por isso um `is_integer`
  # aqui seria guarda que não guarda nada — e é bem diferente da forma anterior,
  # `limit < 1 or limit > 50`, onde ele era indispensável, porque `<` e `>`
  # comparam qualquer termo e `"10" < 1` é `false` pela ordem de termos de Elixir.
  defp parse_limit(limit) when limit in 1..@max_limit, do: {:ok, limit}

  defp parse_limit(_limit), do: {:error, :invalid_limit}
end
