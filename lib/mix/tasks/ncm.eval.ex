defmodule Mix.Tasks.Ncm.Eval do
  @shortdoc "Mede a recuperação contra o conjunto de cenários com gabarito"

  # Prefixada porque `mix eval` já é tarefa do próprio Elixir.

  @moduledoc """
  Roda os cenários de `priv/eval/scenarios.json` contra a busca e imprime as
  métricas, mais **cada erro, um a um**.

      mix ncm.eval                      # :fallback, o padrão
      mix ncm.eval --strategy fts       # a perna léxica sozinha
      mix ncm.eval --limit 20 --file priv/eval/scenarios.json
      mix ncm.eval --only-failures
      mix ncm.eval --strategy trigram
      mix ncm.eval --strategy hybrid

  A lista de erros não é enfeite: trinta cenários existem para serem lidos.
  Recall agregado diz *quanto* falta; a linha de cada falha diz *o quê* — e é
  dela que sai a decisão de mexer no chunk, no ranqueamento ou no modelo.

  Como a busca responde pela edição indexada no banco, o resultado é desta
  máquina e deste momento. O cabeçalho imprime de qual edição cada fonte
  respondeu, para que o número seja reprodutível em vez de anedótico.
  """

  use Mix.Task

  alias NcmClassifier.{Evaluation, Retrieval}

  @requirements ["app.start"]

  @default_file "priv/eval/scenarios.json"
  @ks [1, 3, 5, 10]

  @impl Mix.Task
  def run(argv) do
    {opts, _argv} =
      OptionParser.parse!(argv,
        strict: [file: :string, limit: :integer, only_failures: :boolean, strategy: :string]
      )

    file = Keyword.get(opts, :file, @default_file)
    limit = Keyword.get(opts, :limit, 10)
    strategy = opts |> Keyword.get(:strategy, "fallback") |> strategy!()

    case Evaluation.load_scenarios(file) do
      {:ok, []} ->
        Mix.shell().error("Nenhum cenário em #{file}.")

      {:ok, scenarios} ->
        case Enum.filter(scenarios, &(&1.query == "TODO")) do
          [] ->
            report(scenarios, limit, strategy, Keyword.get(opts, :only_failures, false))

          pendentes ->
            # Medir com consulta por escrever daria um número, e número errado que
            # parece certo é pior do que não medir.
            Mix.shell().error("""
            #{length(pendentes)} de #{length(scenarios)} cenários ainda estão com `query: "TODO"`.

            Falta escrever: #{pendentes |> Enum.map(& &1.id) |> Enum.join(", ")}
            """)
        end

      {:error, {:unreadable_scenarios, path, :enoent}} ->
        Mix.shell().error("""
        Não achei #{path}.

        Crie o arquivo com os casos de gabarito. Veja o formato em
        priv/eval/scenarios.example.json.
        """)

      {:error, reason} ->
        Mix.shell().error("Conjunto inválido: #{inspect(reason)}")
    end
  end

  defp report(scenarios, limit, strategy, only_failures?) do
    # O SQL de cada busca no meio do relatório torna o relatório ilegível.
    Logger.configure(level: :warning)

    # As edições se resolvem **uma vez**, e as mesmas ids vão para toda busca: se
    # cada consulta resolvesse a sua, um reindex no meio da rodada mediria duas
    # edições diferentes dentro do mesmo número.
    load_ids = editions()

    outcomes =
      Evaluation.run(
        scenarios,
        &Retrieval.search(&1, limit: limit, strategy: strategy, data_load_ids: load_ids)
      )

    metrics = Evaluation.metrics(outcomes, @ks)

    Mix.shell().info("")
    Mix.shell().info("#{metrics.scenarios} cenários, top-#{limit}, estratégia #{strategy}\n")

    curve("recall           ", metrics.recall)
    curve("ancestor_recall  ", metrics.ancestor_recall)
    if metrics.note_recall, do: curve("note_recall      ", metrics.note_recall)

    Mix.shell().info("MRR                #{fmt(metrics.mrr)}")
    Mix.shell().info("")

    outcomes
    |> Enum.reject(&(only_failures? and &1.rank == 1))
    |> Enum.each(&detail/1)
  end

  defp editions do
    for source <- [:ncm, :tipi], reduce: [] do
      ids ->
        case Retrieval.current_index(source) do
          {:ok, load} ->
            Mix.shell().info(
              "#{source}: carga #{load.id}, indexada em #{DateTime.to_iso8601(load.indexed_at)}"
            )

            [load.id | ids]

          {:error, :no_index} ->
            Mix.shell().info("#{source}: SEM ÍNDICE — a busca não responde por esta fonte")
            ids
        end
    end
  end

  defp curve(label, values) do
    cells =
      @ks
      |> Enum.map(fn k -> "@#{k}=#{fmt(Map.fetch!(values, k))}" end)
      |> Enum.join("  ")

    Mix.shell().info("#{label}#{cells}")
  end

  defp detail(outcome) do
    %{scenario: scenario, rank: rank, ancestor_rank: ancestor_rank} = outcome

    marca =
      cond do
        rank == 1 -> "ok  "
        rank -> "##{rank} "
        ancestor_rank -> "anc "
        true -> "MISS"
      end

    Mix.shell().info("#{marca} #{scenario.id}  #{scenario.expected_code}  #{scenario.query}")

    if rank != 1 do
      outcome.retrieved
      |> Enum.take(3)
      |> Enum.with_index(1)
      |> Enum.each(fn {result, position} ->
        Mix.shell().info(
          "       #{position}. #{String.pad_trailing(result.citation, 24)} " <>
            String.slice(result.content, 0, 70)
        )
      end)

      if outcome.retrieved == [], do: Mix.shell().info("       (nada recuperado)")
      Mix.shell().info("")
    end
  end

  # Mapeamento explícito em vez de `String.to_existing_atom/1`: o átomo pode não
  # ter sido carregado ainda, e um nome errado merece dizer quais existem em vez
  # de estourar com "not an already existing atom".
  defp strategy!("fts"), do: :fts
  defp strategy!("trigram"), do: :trigram
  defp strategy!("hybrid"), do: :hybrid
  defp strategy!("fallback"), do: :fallback

  defp strategy!(other),
    do: Mix.raise("estratégia desconhecida: #{other}. Use fts, trigram, hybrid ou fallback.")

  defp fmt(value), do: :erlang.float_to_binary(value * 1.0, decimals: 2)
end
