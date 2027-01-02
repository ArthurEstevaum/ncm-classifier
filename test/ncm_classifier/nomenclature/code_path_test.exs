defmodule NcmClassifier.Nomenclature.CodePathTest do
  @moduledoc """
  A regra que transforma uma descrição que não se sustenta sozinha em texto
  recuperável.

  É o teste mais barato do projeto — função pura, mapa pequeno, nenhum banco — e
  defende a decisão de que a recuperação funcione: sem o caminho, 1.673 códigos
  são indexados como a palavra "Outros".
  """

  use ExUnit.Case, async: true

  alias NcmClassifier.Nomenclature.CodePath

  # O ramo real dos equinos, com os quatro níveis que a fonte publica.
  @equinos %{
    "01" => "Animais vivos.",
    "0101" => "Cavalos, asininos e muares, vivos.",
    "01012" => "- Cavalos:",
    "01012100" => "-- Reprodutores de raça pura",
    "01012900" => "-- Outros"
  }

  describe "path/2 — a hierarquia é o próprio código" do
    test "concatena os ancestrais do capítulo até a folha" do
      assert CodePath.path("01012100", @equinos) ==
               "Animais vivos. > Cavalos, asininos e muares, vivos. > Cavalos > Reprodutores de raça pura"
    end

    test "o código mais genérico do mundo deixa de ser ambíguo" do
      # Sozinho, "-- Outros" é a descrição de 530 códigos. No caminho, é um só.
      assert CodePath.path("01012900", @equinos) ==
               "Animais vivos. > Cavalos, asininos e muares, vivos. > Cavalos > Outros"
    end

    test "um capítulo é o próprio caminho" do
      assert CodePath.path("01", @equinos) == "Animais vivos."
    end

    test "percorre os seis níveis, inclusive 5 e 7 dígitos" do
      descriptions = %{
        "85" => "Máquinas elétricas",
        "8516" => "Aquecedores",
        "85162" => "- Aparelhos para aquecimento",
        "851629" => "-- Outros",
        "8516291" => "--- De parede",
        "85162910" => "---- Com resistência"
      }

      assert CodePath.path("85162910", descriptions) ==
               "Máquinas elétricas > Aquecedores > Aparelhos para aquecimento > Outros > De parede > Com resistência"
    end

    test "nível ausente é pulado, não aborta" do
      # Foi verificado que a edição publicada não tem buraco, mas é a fonte que
      # decide quantos níveis publica. Faltar um nível é notícia sobre a fonte,
      # não motivo para perder o código inteiro.
      sem_cinco = Map.delete(@equinos, "01012")

      assert CodePath.path("01012100", sem_cinco) ==
               "Animais vivos. > Cavalos, asininos e muares, vivos. > Reprodutores de raça pura"
    end

    test "código ausente do mapa devolve caminho sem ele" do
      assert CodePath.path("01019900", @equinos) ==
               "Animais vivos. > Cavalos, asininos e muares, vivos."
    end
  end

  describe "clean/1 — as marcas que o caminho já expressa" do
    test "tira um e dois travessões" do
      assert CodePath.clean("- Cavalos") == "Cavalos"
      assert CodePath.clean("-- Reprodutores de raça pura") == "Reprodutores de raça pura"
    end

    test "tira os dois-pontos finais" do
      assert CodePath.clean("- Cavalos:") == "Cavalos"
    end

    test "mantém travessão e dois-pontos no meio do texto" do
      # `Ex 01 - alguma coisa` e `terras corantes: ferro` perderiam sentido.
      assert CodePath.clean("Óxidos de ferro; terras corantes: hematita") ==
               "Óxidos de ferro; terras corantes: hematita"

      assert CodePath.clean("-- Partes - de uso geral") == "Partes - de uso geral"
    end

    test "tira a tag e mantém o conteúdo" do
      assert CodePath.clean("-- <i>Waffles</i> e <i>wafers</i>") == "Waffles e wafers"
      assert CodePath.clean("<i>Saccharomyces boulardii</i>") == "Saccharomyces boulardii"
    end

    test "remover a tag de subscrito remonta a fórmula" do
      # Este é o ganho que não é só cosmético. Mantendo a tag, o `tsvector`
      # indexa `fe`, `2`, `o` e `3` soltos, e quem digita "Fe2O3" não acha nada.
      assert CodePath.clean("Plásticas, com um teor de Fe<sub>2</sub>O<sub>3</sub>") ==
               "Plásticas, com um teor de Fe2O3"

      assert CodePath.clean("Preparações com vitamina B<sub>12</sub>") ==
               "Preparações com vitamina B12"
    end

    test "não mexe em texto que não tem marca" do
      assert CodePath.clean("Animais vivos.") == "Animais vivos."
    end

    test "descrição que é só marca vira vazio" do
      assert CodePath.clean("- :") == ""
    end
  end

  describe "path/2 — o que não pode sair malformado" do
    test "segmento vazio não vira separador solto" do
      # ` >  > ` afirmaria um nível que não tem texto. Melhor um nível a menos.
      descriptions = %{"01" => "Animais vivos.", "0101" => "- :", "01012100" => "-- Outros"}

      assert CodePath.path("01012100", descriptions) == "Animais vivos. > Outros"
    end
  end

  describe "paths/1" do
    test "devolve um caminho por código, na mesma chave" do
      paths = CodePath.paths(@equinos)

      assert map_size(paths) == map_size(@equinos)
      assert paths["01"] == "Animais vivos."

      assert paths["01012100"] ==
               "Animais vivos. > Cavalos, asininos e muares, vivos. > Cavalos > Reprodutores de raça pura"
    end

    test "cada código recebe o seu, não o do vizinho" do
      paths = CodePath.paths(@equinos)

      assert paths["01012100"] =~ "Reprodutores"
      refute paths["01012100"] =~ "Outros"
      assert paths["01012900"] =~ "Outros"
      refute paths["01012900"] =~ "Reprodutores"
    end
  end
end
