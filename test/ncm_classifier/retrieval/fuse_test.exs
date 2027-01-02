defmodule NcmClassifier.Retrieval.FuseTest do
  @moduledoc """
  A fusão por posição.

  Fundir por **score** seria errado: `ts_rank` e `word_similarity` não vivem na
  mesma escala, e somá-los deixaria o de maior amplitude decidir sozinho. RRF usa
  só a posição, que é comparável entre ranqueadores por construção — e é o que
  permite a terceira perna entrar sem recalibrar nada.
  """

  use ExUnit.Case, async: true

  alias NcmClassifier.Retrieval

  defp r(citation, score \\ 1.0, leg \\ :fts) do
    %{
      citation: citation,
      code: nil,
      code_formatted: nil,
      description: nil,
      chapter: nil,
      content: "",
      score: score,
      matched_by: [leg]
    }
  end

  test "o consenso vence o primeiro lugar isolado" do
    # `b` é segundo nas duas listas; `a` é primeiro numa e ausente na outra.
    # 2/(60+2) > 1/(60+1): duas confirmações moderadas superam uma confiança só.
    fused = Retrieval.fuse([[r("a"), r("b")], [r("c"), r("b")]])

    assert Enum.map(fused, & &1.citation) == ["b", "a", "c"]
  end

  test "primeiro lugar nas duas listas fica em primeiro" do
    fused = Retrieval.fuse([[r("a"), r("b")], [r("a"), r("c")]])

    assert hd(fused).citation == "a"
  end

  test "uma lista só preserva a ordem dela" do
    fused = Retrieval.fuse([[r("a"), r("b"), r("c")]])

    assert Enum.map(fused, & &1.citation) == ["a", "b", "c"]
  end

  test "o score original é substituído pelo da fusão" do
    # Carregar adiante um `ts_rank` depois da fusão seria mentir sobre o que
    # ordenou o resultado.
    [primeiro | _] = Retrieval.fuse([[r("a", 0.9)], [r("a", 0.1)]])

    assert_in_delta primeiro.score, 2 / 61, 0.0001
  end

  test "k amortece as primeiras posições" do
    # Com k pequeno, o primeiro lugar isolado domina; com k grande, o consenso
    # pesa mais. É o parâmetro que decide entre confiar numa perna e exigir
    # concordância.
    rankings = [[r("a"), r("b")], [r("c"), r("b")]]

    assert hd(Retrieval.fuse(rankings, 0)).citation == "a"
    assert hd(Retrieval.fuse(rankings, 60)).citation == "b"
  end

  test "listas vazias não estouram" do
    assert Retrieval.fuse([[], []]) == []
    assert Retrieval.fuse([]) == []
  end

  test "duplicata dentro da mesma lista soma uma vez por ocorrência" do
    # Não deveria acontecer — a citação é única por edição —, mas se acontecer o
    # resultado tem de ser determinístico em vez de depender da ordem do grupo.
    fused = Retrieval.fuse([[r("a"), r("a")]])

    assert length(fused) == 1
  end

  describe "matched_by" do
    test "junta as pernas que acharam a mesma citação" do
      # A única afirmação de confiança possível sem calibração: quais
      # ranqueamentos concordaram. Fato observado, não estimativa.
      [fused] = Retrieval.fuse([[r("a", 1.0, :fts)], [r("a", 0.7, :trigram)]])

      assert fused.matched_by == [:fts, :trigram]
    end

    test "uma perna só aparece sozinha" do
      [fused] = Retrieval.fuse([[r("a", 1.0, :trigram)]])

      assert fused.matched_by == [:trigram]
    end

    test "a ordem é estável, não a de chegada" do
      [fused] = Retrieval.fuse([[r("a", 1.0, :trigram)], [r("a", 1.0, :fts)]])

      assert fused.matched_by == [:fts, :trigram]
    end
  end
end
