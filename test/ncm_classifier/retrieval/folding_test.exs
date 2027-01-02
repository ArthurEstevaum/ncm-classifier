defmodule NcmClassifier.Retrieval.FoldingTest do
  use ExUnit.Case, async: true

  alias NcmClassifier.Retrieval.Folding

  test "tira acento sem tabela de equivalência" do
    # Em NFD, "á" é "a" seguido de U+0301. Remover a marca combinante vale para
    # qualquer diacrítico, inclusive os que ainda não vimos no arquivo.
    assert Folding.fold("Águas Minerais") == "aguas minerais"
    assert Folding.fold("Preparação à base de cereais") == "preparacao a base de cereais"
    assert Folding.fold("AÇÚCAR") == "acucar"
    assert Folding.fold("ambiguïdade") == "ambiguidade"
  end

  test "preserva dígito e composição química" do
    assert Folding.fold("Fe2O3") == "fe2o3"
  end

  test "é idempotente" do
    # Dobrar duas vezes tem de dar o mesmo: a consulta pode passar por aqui mais
    # de uma vez no caminho até o banco.
    once = Folding.fold("Águas Minerais")
    assert Folding.fold(once) == once
  end

  test "texto já dobrado não muda" do
    assert Folding.fold("aguas minerais") == "aguas minerais"
  end
end
