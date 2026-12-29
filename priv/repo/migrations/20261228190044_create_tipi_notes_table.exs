defmodule NcmClassifier.Repo.Migrations.CreateTipiNotesTable do
  use Ecto.Migration

  def change do
    create table(:tipi_notes) do
      add :data_load_id, references(:data_loads, on_delete: :delete_all), null: false

      # Uma das duas é sempre nula: nota de seção não tem capítulo, e nota de
      # capítulo carrega os dois, porque a seção localiza o capítulo.
      add :section, :string
      add :chapter, :integer

      # Precisa ser coluna, diferente do `kind` derivado dos lançamentos: ele vem
      # do cabeçalho que precedeu a nota no documento e não é recuperável a
      # partir da linha.
      add :kind, :string, null: false

      # Texto, não inteiro: a Nota Complementar se numera "22-1".
      add :number, :string, null: false

      add :text, :text, null: false
      add :sequence, :integer, null: false

      timestamps(type: :utc_datetime)
    end

    # A citação é a chave natural: "Capítulo 22, Nota 1" identifica uma nota
    # dentro de uma edição. `nulls_distinct: false` porque `chapter` é nulo nas
    # notas de seção e `section` nunca é nulo — sem isso, duas notas de seção
    # com o mesmo número não colidiriam, já que no Postgres dois NULL são
    # distintos por padrão.
    create unique_index(:tipi_notes, [:data_load_id, :kind, :section, :chapter, :number],
             nulls_distinct: false
           )

    # O caminho de recuperação: as notas que valem para um capítulo são as dele
    # mais as da seção que o contém.
    create index(:tipi_notes, [:data_load_id, :chapter])
    create index(:tipi_notes, [:data_load_id, :section])
  end
end
