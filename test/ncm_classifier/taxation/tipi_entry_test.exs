defmodule NcmClassifier.Taxation.TipiEntryTest do
  @moduledoc """
  A costura entre o schema e a migration, como em
  `NcmClassifier.Nomenclature.NcmCodeTest`: o que se verifica é que os nomes
  declarados em `check_constraint/3` e `unique_constraint/3` batem com as
  constraints que existem no banco.

  Sem vigência por linha, o invariante aqui é mais simples que o dos
  `ncm_codes`: não há sobreposição a proibir, só duplicata — e o quarto estado
  da alíquota, que não pode existir.
  """

  use NcmClassifier.DataCase, async: true

  import NcmClassifier.SourcesFixtures

  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Taxation.TipiEntry

  @previous_datetime ~U[2026-12-01 07:35:42Z]
  @current_datetime ~U[2026-12-26 07:35:42Z]

  defp attrs(%DataLoad{} = data_load, overrides \\ %{}) do
    Map.merge(
      %{
        data_load_id: data_load.id,
        chapter: 22,
        code: "22011000",
        description: "-Águas minerais e águas gaseificadas",
        rate: Decimal.new("2.60"),
        not_taxed: false,
        sequence: 1
      },
      Map.new(overrides)
    )
  end

  # `mode: :savepoint` porque uma violação de constraint aborta a transação
  # inteira, e o Sandbox já abriu uma. Sem o savepoint, o primeiro erro esperado
  # inviabiliza qualquer escrita seguinte no mesmo teste.
  defp insert(%DataLoad{} = data_load, overrides \\ %{}) do
    data_load
    |> attrs(overrides)
    |> TipiEntry.changeset()
    |> Repo.insert(mode: :savepoint)
  end

  defp tipi_load(overrides \\ %{}),
    do: completed_data_load_fixture(Map.merge(%{source: :tipi}, Map.new(overrides)))

  describe "os três estados da alíquota" do
    test "incidência com alíquota" do
      assert {:ok, entry} = insert(tipi_load(), %{rate: Decimal.new("9.75")})

      assert Decimal.equal?(entry.rate, Decimal.new("9.75"))
      refute entry.not_taxed
    end

    test "incidência com alíquota nula é diferente de não-tributado" do
      load = tipi_load()

      assert {:ok, zero} = insert(load, %{rate: Decimal.new("0")})

      assert {:ok, nt} =
               insert(load, %{code: "22019000", rate: nil, not_taxed: true, sequence: 2})

      assert Decimal.equal?(zero.rate, Decimal.new("0"))
      refute zero.not_taxed

      assert nt.rate == nil
      assert nt.not_taxed
    end

    test "linha sem alíquota é posição, não zero" do
      assert {:ok, entry} = insert(tipi_load(), %{code: "2201", rate: nil})

      assert entry.rate == nil
      refute entry.not_taxed
    end

    test "alíquota de 961% cabe no tipo da coluna" do
      # Foi o maior valor do arquivo real, e o que exigiu `numeric(6,2)` em vez
      # de `numeric(5,2)`. A cauda da distribuição é onde a decisão de tipo mora.
      assert {:ok, entry} = insert(tipi_load(), %{rate: Decimal.new("961.00")})

      assert Decimal.equal?(entry.rate, Decimal.new("961"))
    end
  end

  describe "check constraint do quarto estado" do
    test "não-tributado com alíquota é recusado pelo banco" do
      assert {:error, changeset} =
               insert(tipi_load(), %{not_taxed: true, rate: Decimal.new("5")})

      assert errors_on(changeset).not_taxed != []
    end

    test "alíquota negativa é recusada na validação" do
      assert {:error, changeset} = insert(tipi_load(), %{rate: Decimal.new("-1")})

      assert errors_on(changeset).rate != []
    end
  end

  describe "índice único parcial" do
    test "o mesmo código não se repete dentro de uma edição" do
      load = tipi_load()
      assert {:ok, _} = insert(load)

      assert {:error, changeset} = insert(load, %{sequence: 2})
      assert errors_on(changeset) != %{}
    end

    test "várias continuações convivem, porque o índice as ignora" do
      # Elas têm `code` nulo, e é por isso que o índice é parcial: sem o
      # `WHERE code IS NOT NULL`, dois Ex-tarifários colidiriam.
      load = tipi_load()

      assert {:ok, _} = insert(load, %{code: nil, description: "Ex 01 -", sequence: 2})
      assert {:ok, _} = insert(load, %{code: nil, description: "Ex 02 -", sequence: 3})
    end

    test "o mesmo código em edições diferentes é permitido" do
      previous = tipi_load(%{downloaded_at: @previous_datetime})
      current = tipi_load(%{downloaded_at: @current_datetime})

      assert {:ok, _} = insert(previous, %{rate: Decimal.new("2.60")})
      assert {:ok, _} = insert(current, %{rate: Decimal.new("3.25")})
    end
  end

  describe "foreign key" do
    test "carga inexistente vira erro de changeset, não exceção" do
      load = tipi_load()

      assert {:error, changeset} = insert(load, %{data_load_id: load.id + 1_000})
      assert errors_on(changeset).data_load_id != []
    end
  end
end
