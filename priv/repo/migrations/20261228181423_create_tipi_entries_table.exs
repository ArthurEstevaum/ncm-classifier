defmodule NcmClassifier.Repo.Migrations.CreateTipiEntriesTable do
  use Ecto.Migration

  def change do
    create table(:tipi_entries) do
      add :data_load_id, references(:data_loads, on_delete: :delete_all), null: false

      # O escopo é parcial de propósito — dois ou três capítulos. Sem esta
      # coluna não há como distinguir "código não existe" de "não ingerimos
      # aquele capítulo", que são respostas diferentes para o cliente.
      add :chapter, :integer, null: false

      # Anuláveis: linha de continuação (Ex-tarifário, descrição desdobrada) não
      # tem código próprio e se pendura no código anterior.
      add :code, :string
      add :parent_code, :string

      add :description, :text, null: false

      # A maior alíquota do arquivo é 961% — há 300, 393, 417, 637 e 824
      # também. `numeric(5,2)` comportaria 961 por pouco demais; seis dígitos
      # dão folga até 9999,99. Duas casas decimais é o máximo observado.
      add :rate, :decimal, precision: 6, scale: 2

      # `NT` não é zero: zero é incidência com alíquota nula, `NT` é produto
      # fora do campo de incidência do IPI. Colapsar os dois apagaria uma
      # distinção normativa.
      add :not_taxed, :boolean, null: false, default: false

      # Ordem do documento, por carga. Serve para reconstruir o capítulo como
      # publicado e para ancorar as continuações ao que as precede.
      add :sequence, :integer, null: false

      timestamps(type: :utc_datetime)
    end

    # O quarto estado que não pode existir: não-tributado com alíquota.
    create constraint(:tipi_entries, :not_taxed_has_no_rate,
             check: "NOT (not_taxed AND rate IS NOT NULL)"
           )

    # O análogo da exclusion constraint dos `ncm_codes`, com instrumento mais
    # simples porque o problema é mais simples: a TIPI não traz vigência por
    # linha, então não há sobreposição a proibir — só duplicata. Parcial porque
    # as continuações têm `code` nulo e são muitas.
    #
    # Serve também como o índice da consulta principal da tax engine.
    create unique_index(:tipi_entries, [:data_load_id, :code], where: "code IS NOT NULL")

    create index(:tipi_entries, [:data_load_id, :chapter])
  end
end
