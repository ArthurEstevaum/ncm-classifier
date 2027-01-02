defmodule NcmClassifier.Retrieval.Folding do
  @moduledoc """
  Dobra acento e caixa, para a busca por trigrama.

  ## Por que em Elixir e não no banco

  O `tsvector` resolve acento dentro da configuração `portuguese_unaccent`, e por
  isso a coluna dele pode ser gerada. Trigrama não tem configuração: a dobra teria
  de estar na expressão do índice, e `unaccent()` é `STABLE` — o Postgres recusa.

  A saída que se acha por aí é embrulhar `unaccent()` numa função declarada
  `IMMUTABLE`. É mentira sobre a volatilidade, e é assim que um índice fica
  corrompido no dia em que o dicionário muda.

  Dobrar aqui, na indexação, resolve sem truque: a coluna vira texto comum, o
  índice não tem expressão nenhuma, e a regra fica testável como função pura — do
  mesmo jeito que `CodePath`.

  ## O que ela faz

  Decompõe em NFD, descarta as marcas combinantes e baixa a caixa.

      "Águas Minerais"  ->  "aguas minerais"
      "Fe2O3"           ->  "fe2o3"

  Decompor é o que permite tirar o acento sem tabela de equivalência: em NFD,
  "á" é "a" seguido de U+0301, e basta remover o segundo. Vale para qualquer
  diacrítico do português — ã, ç, ô, ü — e para os que ainda não vimos.
  """

  # Marcas combinantes: acentos, cedilha, til. Depois do NFD elas estão
  # separadas da letra que modificam.
  @combining ~r/[\x{0300}-\x{036F}]/u

  @doc """
  O texto dobrado, como a consulta e o conteúdo precisam estar para se comparar.

  Os dois lados passam por aqui. Dobrar só um deles é o bug que não dá erro.
  """
  @spec fold(String.t()) :: String.t()
  def fold(text) when is_binary(text) do
    text
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(@combining, "")
    |> String.downcase()
  end
end
