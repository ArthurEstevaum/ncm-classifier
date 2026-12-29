defmodule NcmClassifier.Repo.Migrations.AddAmendingActsToDataLoads do
  use Ecto.Migration

  # Array nativo em vez de `jsonb`: a lista é plana e de um tipo só, então o
  # array é tipado (jsonb aceitaria um número ou um objeto ali dentro) e responde
  # a `@>` e `&&` com índice GIN, se um dia precisar.
  #
  # Anulável de propósito. Um `[]` obrigatório afirmaria "verificamos e não há
  # atos de alteração", quando a verdade para a NCM é "esta fonte não declara
  # isso". Nulo distingue ausência de informação de informação de ausência.
  def change do
    alter table(:data_loads) do
      add :amending_acts, {:array, :string}
    end
  end
end
