defmodule NcmClassifier.EvaluationTest do
  @moduledoc """
  A régua.

  Se a régua estiver errada, todo número que ela produzir está errado — e, pior,
  parecerá certo. Por isso ela é testada antes de medir qualquer coisa, e o caso
  que mais importa aqui é o do **crédito assimétrico**: ancestral conta, e
  descendente não.
  """

  use ExUnit.Case, async: true

  alias NcmClassifier.Evaluation

  defp scenario(attrs \\ %{}) do
    Map.merge(
      %{
        id: "caso-1",
        query: "forno de micro-ondas",
        expected_code: "85165000",
        expected_notes: [],
        source: nil,
        comment: nil
      },
      attrs
    )
  end

  defp results(codes) do
    Enum.map(codes, fn
      {citation, code} -> %{citation: citation, code: code, chapter: nil, content: "", score: 1.0}
      code -> %{citation: "NCM #{code}", code: code, chapter: nil, content: "", score: 1.0}
    end)
  end

  describe "outcome/2 — a posição do acerto" do
    test "primeiro lugar é rank 1" do
      assert %{rank: 1} = Evaluation.outcome(scenario(), results(["85165000", "85166000"]))
    end

    test "conta a partir de um, não de zero" do
      assert %{rank: 3} =
               Evaluation.outcome(scenario(), results(["111", "222", "85165000"]))
    end

    test "ausente é nil, não zero" do
      # Zero seria indistinguível de "veio em posição zero" na hora de somar.
      assert %{rank: nil} = Evaluation.outcome(scenario(), results(["111", "222"]))
    end

    test "nada recuperado é nil" do
      assert %{rank: nil, ancestor_rank: nil} = Evaluation.outcome(scenario(), [])
    end
  end

  describe "outcome/2 — o crédito é assimétrico" do
    test "ancestral conta como vizinhança" do
      # Pediu `85165000`, veio a posição `8516`. A vizinhança está certa e falta o
      # último nível — não é o mesmo erro que devolver um capítulo alheio.
      assert %{rank: nil, ancestor_rank: 1} =
               Evaluation.outcome(scenario(), results(["8516"]))
    end

    test "descendente NÃO conta" do
      # Pediu a posição `8516` e recebeu o item `85165000`: é afirmação mais forte
      # do que a fonte autoriza. Aproximar para cima é erro, não aproximação.
      assert %{rank: nil, ancestor_rank: nil} =
               Evaluation.outcome(scenario(%{expected_code: "8516"}), results(["85165000"]))
    end

    test "acerto exato também conta como vizinhança" do
      # Senão um acerto perfeito apareceria como falha de ancestral.
      assert %{rank: 1, ancestor_rank: 1} =
               Evaluation.outcome(scenario(), results(["85165000"]))
    end

    test "prefixo de outro ramo não conta" do
      # `8` é prefixo de `85165000` como string, mas não é um nível da NCM.
      # O crédito vem de o resultado ser um código publicado, e códigos de um
      # dígito não existem.
      assert %{ancestor_rank: 2} =
               Evaluation.outcome(scenario(), results(["8", "85"]))
    end

    test "o ancestral mais próximo não precisa vir antes do mais distante" do
      assert %{ancestor_rank: 1} = Evaluation.outcome(scenario(), results(["85", "8516"]))
    end
  end

  describe "outcome/2 — notas" do
    test "a nota esperada é achada pela citação" do
      cenario = scenario(%{expected_notes: ["Capítulo 22, Nota 1"]})

      resultados = results([{"NCM 2201.10.00", "22011000"}, {"Capítulo 22, Nota 1", nil}])

      assert %{note_rank: 2} = Evaluation.outcome(cenario, resultados)
    end

    test "cenário que não declara nota tem note_rank nulo" do
      assert %{note_rank: nil} = Evaluation.outcome(scenario(), results(["85165000"]))
    end

    test "chunk de nota não é confundido com código" do
      # Nota tem `code` nulo. Se o nil casasse com o esperado, toda nota contaria
      # como acerto.
      resultados = results([{"Capítulo 85, Nota 1", nil}])

      assert %{rank: nil, ancestor_rank: nil} = Evaluation.outcome(scenario(), resultados)
    end
  end

  describe "metrics/2" do
    test "a curva de recall é cumulativa" do
      outcomes = [
        Evaluation.outcome(scenario(%{id: "a"}), results(["85165000"])),
        Evaluation.outcome(scenario(%{id: "b"}), results(["111", "222", "85165000"])),
        Evaluation.outcome(scenario(%{id: "c"}), results(["111"]))
      ]

      metrics = Evaluation.metrics(outcomes, [1, 3, 5])

      assert metrics.scenarios == 3
      assert_in_delta metrics.recall[1], 1 / 3, 0.001
      assert_in_delta metrics.recall[3], 2 / 3, 0.001
      assert_in_delta metrics.recall[5], 2 / 3, 0.001
    end

    test "MRR distingue achar em primeiro de achar em décimo" do
      primeiro = Evaluation.outcome(scenario(), results(["85165000"]))
      quarto = Evaluation.outcome(scenario(), results(["1", "2", "3", "85165000"]))

      assert Evaluation.metrics([primeiro], [1]).mrr == 1.0
      assert Evaluation.metrics([quarto], [1]).mrr == 0.25
      assert_in_delta Evaluation.metrics([primeiro, quarto], [1]).mrr, 0.625, 0.001
    end

    test "falha não entra no MRR como zero disfarçado" do
      falha = Evaluation.outcome(scenario(), [])
      assert Evaluation.metrics([falha], [1]).mrr == 0.0
    end

    test "note_recall é nulo quando nenhum cenário declara nota" do
      # Medir cobertura de nota sobre casos que não a declaram diluiria o número
      # com zeros que não significam erro.
      outcomes = [Evaluation.outcome(scenario(), results(["85165000"]))]

      assert Evaluation.metrics(outcomes, [1]).note_recall == nil
    end

    test "note_recall só conta os cenários que declaram nota" do
      com_nota =
        Evaluation.outcome(
          scenario(%{expected_notes: ["Capítulo 22, Nota 1"]}),
          results([{"Capítulo 22, Nota 1", nil}])
        )

      sem_nota = Evaluation.outcome(scenario(), results(["85165000"]))

      metrics = Evaluation.metrics([com_nota, sem_nota], [1])

      assert metrics.note_recall[1] == 1.0
    end

    test "conjunto vazio não divide por zero" do
      metrics = Evaluation.metrics([], [1, 5])

      assert metrics.scenarios == 0
      assert metrics.recall[1] == 0.0
      assert metrics.mrr == 0.0
    end
  end

  describe "load_scenarios/1" do
    defp write_json(content) do
      path = Path.join(System.tmp_dir!(), "eval-#{System.unique_integer([:positive])}.json")
      File.write!(path, content)
      on_exit(fn -> File.rm(path) end)
      path
    end

    test "aceita a forma pontuada, que é como as Soluções de Consulta escrevem" do
      path =
        write_json("""
        [{"id": "a", "query": "forno", "expected_code": "8516.50.00"}]
        """)

      assert {:ok, [scenario]} = Evaluation.load_scenarios(path)
      assert scenario.expected_code == "85165000"
    end

    test "carrega os campos opcionais" do
      path =
        write_json("""
        [{"id": "a", "query": "q", "expected_code": "8516",
          "expected_notes": ["Capítulo 85, Nota 1"],
          "source": "SC COSIT nº 0/0000", "comment": "porquê"}]
        """)

      assert {:ok, [scenario]} = Evaluation.load_scenarios(path)
      assert scenario.expected_notes == ["Capítulo 85, Nota 1"]
      assert scenario.source == "SC COSIT nº 0/0000"
      assert scenario.comment == "porquê"
    end

    test "aborta no primeiro caso sem campo obrigatório, dizendo qual" do
      # Gabarito incompleto mede a coisa errada em silêncio, que é pior do que
      # não medir. Mesma convenção dos parsers.
      path =
        write_json("""
        [{"id": "a", "query": "q", "expected_code": "8516"},
         {"id": "b", "query": "q"}]
        """)

      assert {:error, {:malformed_scenario, "b", :missing_required_fields}} =
               Evaluation.load_scenarios(path)
    end

    test "recusa código que não pode existir" do
      path = write_json(~s([{"id": "a", "query": "q", "expected_code": "85.X6"}]))

      assert {:error, {:malformed_scenario, "a", {:invalid_code, "85.X6"}}} =
               Evaluation.load_scenarios(path)
    end

    test "recusa consulta vazia" do
      path = write_json(~s([{"id": "a", "query": "", "expected_code": "8516"}]))

      assert {:error, {:malformed_scenario, "a", :missing_required_fields}} =
               Evaluation.load_scenarios(path)
    end

    test "recusa JSON que não é uma lista" do
      path = write_json(~s({"id": "a"}))

      assert {:error, {:malformed_scenarios, :expected_a_list}} =
               Evaluation.load_scenarios(path)
    end

    test "arquivo inválido e arquivo ausente são erros diferentes" do
      assert {:error, {:malformed_json, _}} = Evaluation.load_scenarios(write_json("{não é json"))

      assert {:error, {:unreadable_scenarios, _, :enoent}} =
               Evaluation.load_scenarios("/nao/existe/scenarios.json")
    end

    test "conjunto vazio carrega como lista vazia" do
      assert {:ok, []} = Evaluation.load_scenarios(write_json("[]"))
    end
  end

  describe "run/2" do
    test "chama a busca uma vez por cenário, com a consulta do cenário" do
      pai = self()

      search = fn query ->
        send(pai, {:searched, query})
        results(["85165000"])
      end

      cenarios = [scenario(%{id: "a", query: "um"}), scenario(%{id: "b", query: "dois"})]

      assert [%{rank: 1}, %{rank: 1}] = Evaluation.run(cenarios, search)

      assert_received {:searched, "um"}
      assert_received {:searched, "dois"}
    end
  end
end
