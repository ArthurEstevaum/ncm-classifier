defmodule NcmClassifier.Nomenclature.CodePath do
  @moduledoc """
  O caminho completo de um código NCM: a descrição dele mais a dos ancestrais.

  ## Por que isto existe

  A descrição publicada de um código não se sustenta sozinha:

      0101      Cavalos, asininos e muares, vivos.
      01012     - Cavalos:
      01012100  -- Reprodutores de raça pura

  Os travessões são a própria fonte dizendo "eu dependo do que veio antes". E o
  caso extremo não é raro: **a descrição inteira de 1.673 códigos é a palavra
  "Outros"**, e passa de 3.200 somando as variantes. Indexar a coluna
  `description` como ela vem produz milhares de entradas idênticas.

  O caminho resolve isso sem inventar nada — o texto todo já está na fonte, só
  está espalhado pela hierarquia.

      "Animais vivos. > Cavalos, asininos e muares, vivos. > Cavalos > Reprodutores de raça pura"

  ## A hierarquia é o próprio código

  Não há coluna de pai: o ancestral de um código é o maior prefixo dele que
  existe na edição. Os níveis são seis — 2, 4, 5, 6, 7 e 8 dígitos — e foi
  verificado contra a edição publicada que **todo** código abaixo de capítulo tem
  pelo menos um prefixo existente. Ainda assim, nível ausente é pulado em vez de
  abortar: é a fonte que decide quantos níveis publica, e uma edição futura pode
  publicar menos.

  ## Função pura

  Recebe um mapa de código para descrição, devolve texto. Não toca no banco — é o
  que permite testar a regra, e quebrá-la de propósito para provar que o teste a
  defende, sem fixture nenhuma.
  """

  @levels [2, 4, 5, 6, 7, 8]

  @doc """
  Os níveis que a NCM publica, em dígitos.

  Não são pares: a nomenclatura tem 5 e 7 dígitos além de 2, 4, 6 e 8. Exposto
  porque é um fato sobre a fonte que outros módulos precisam — e duplicar a lista
  é como ela passa a divergir.
  """
  @spec levels() :: [pos_integer()]
  def levels, do: @levels

  @doc """
  O caminho de cada código do mapa, na mesma chave.

      paths(%{"01" => "Animais vivos.", "0101" => "Cavalos, vivos."})
      #=> %{"01" => "Animais vivos.", "0101" => "Animais vivos. > Cavalos, vivos."}
  """
  @spec paths(%{String.t() => String.t()}) :: %{String.t() => String.t()}
  def paths(descriptions) when is_map(descriptions) do
    Map.new(descriptions, fn {code, _description} -> {code, path(code, descriptions)} end)
  end

  @doc """
  O caminho de um código, dado o mapa de descrições da mesma edição.

  O mapa tem de ser o da edição em questão. Montar o caminho de um código com as
  descrições de outra edição produziria um texto que nunca foi publicado.
  """
  @spec path(String.t(), %{String.t() => String.t()}) :: String.t()
  def path(code, descriptions) when is_binary(code) and is_map(descriptions) do
    @levels
    |> Enum.filter(&(&1 <= byte_size(code)))
    |> Enum.flat_map(&ancestor(code, &1, descriptions))
    |> Enum.join(" > ")
  end

  @doc """
  A descrição sem as marcas que a hierarquia já expressa.

      "-- <i>Waffles</i> e <i>wafers</i>"  ->  "Waffles e wafers"
      "- Cavalos:"                         ->  "Cavalos"

  Três limpezas, e a ordem importa.

  **As tags primeiro.** O JSON da Receita traz marcação HTML — `<i>` para termo
  estrangeiro ou nome científico, `<sup>` e `<sub>` para fórmula. São 1.056
  descrições, com três tags distintas. Remover a tag e **manter** o conteúdo não
  é só tirar ruído: `Fe<sub>2</sub>O<sub>3</sub>` vira `Fe2O3`, que é a fórmula
  de verdade e a forma que alguém digitaria. Mantendo a tag, o `tsvector` indexa
  `fe`, `2`, `o` e `3` soltos e ninguém acha a fórmula.

  **Depois os travessões.** Eles marcam o nível, e o caminho passou a marcá-lo
  com ` > `. Deixá-los é dizer a mesma coisa duas vezes, numa linguagem que o
  modelo de embedding não fala.

  **Por último os dois-pontos finais.** `- Cavalos:` quer dizer "o que vem a
  seguir se subdivide assim"; dentro do caminho, o que vem a seguir já está logo
  ali. São 1.024 descrições, todas elas também marcadas com travessão.

  Nada disso altera `ncm_codes.description`, que continua sendo o que a fonte
  publicou. A limpeza existe só no texto derivado.
  """
  @spec clean(String.t()) :: String.t()
  def clean(description) when is_binary(description) do
    description
    |> String.replace(~r{</?[a-zA-Z][a-zA-Z0-9]*>}, "")
    |> String.replace(~r{^[\s-]+}, "")
    |> String.replace(~r{\s*:\s*$}, "")
    |> String.trim()
  end

  defp ancestor(code, level, descriptions) do
    case Map.fetch(descriptions, binary_part(code, 0, level)) do
      {:ok, description} -> keep(clean(description))
      :error -> []
    end
  end

  # Segmento que limpa para nada não entra: senão o caminho sai com ` >  > ` no
  # meio, afirmando um nível que não tem texto.
  defp keep(""), do: []
  defp keep(segment), do: [segment]
end
