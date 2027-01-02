defmodule NcmClassifier.Retrieval.IndexationWorker do
  @moduledoc """
  Monta o corpus das cargas que ainda não têm um.

  ## Por que não recebe o id da carga

  O caminho óbvio seria a ingestão passar `%{"data_load_id" => id}`. Este worker
  não aceita argumento nenhum de propósito: ele indexa **tudo que está
  pendente**, e com isso a mesma peça serve a dois gatilhos diferentes.

    * a **ingestão** o enfileira ao concluir uma carga nova — para indexar logo
    * o **cron** o enfileira periodicamente — para pegar o que o elo perdeu

  O segundo gatilho não é zelo excessivo. Se o job encadeado se perder — fila
  podada, deploy no meio da execução, tentativas esgotadas —, a carga fica com
  `indexed_at` nulo para sempre e a busca segue respondendo pela edição anterior
  **sem nada denunciar**. Silêncio que parece normalidade é exatamente o modo de
  falha que este projeto existe para não repetir.

  Como `index_load/1` devolve sucesso para carga já indexada, rodar duas vezes não
  faz mal — e é isso que deixa os dois gatilhos conviverem sem coordenação.

  ## Unicidade

  `period: :infinity` sobre os estados pendentes: cron e elo podem disparar ao
  mesmo tempo, e o que se quer é **um** job esperando, não dois fazendo a mesma
  varredura. O Oban resolve a colisão devolvendo o job que já existe.
  """

  use Oban.Worker,
    queue: :ingestion,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  alias NcmClassifier.Retrieval

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    case Retrieval.index_pending() do
      {:ok, []} -> {:ok, :nothing_to_index}
      {:ok, indexed} -> {:ok, {:indexed, length(indexed)}}
      {:error, reason} -> classify(reason)
    end
  end

  # Mesmo critério do `IngestionWorker`: `:cancel` para o que não melhora com
  # retentativa. Carga incompleta não fica completa sozinha, e fonte sem
  # estratégia de indexação não ganha uma por insistência.
  defp classify({_load_id, :load_not_completed} = reason), do: {:cancel, reason}
  defp classify({_load_id, {:source_not_indexable, _}} = reason), do: {:cancel, reason}
  defp classify(reason), do: {:error, reason}
end
