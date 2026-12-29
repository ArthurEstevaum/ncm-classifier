defmodule NcmClassifier.Taxation.TipiNoteTest do
  @moduledoc """
  A costura entre o schema e a migration das notas.

  O invariante aqui é a **citação como chave**: dentro de uma edição,
  "Capítulo 22, Nota 1" identifica uma nota. É o que o índice único afirma — e
  ele precisa de `nulls_distinct: false`, porque `chapter` é nulo nas notas de
  seção e, no Postgres, dois NULL são distintos por padrão.
  """

  use NcmClassifier.DataCase, async: true

  import NcmClassifier.SourcesFixtures

  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Taxation.TipiNote

  @previous_datetime ~U[2026-12-01 07:35:42Z]
  @current_datetime ~U[2026-12-26 07:35:42Z]

  defp tipi_load(overrides \\ %{}),
    do: completed_data_load_fixture(Map.merge(%{source: :tipi}, Map.new(overrides)))

  # `mode: :savepoint` porque violação de constraint aborta a transação que o
  # Sandbox já abriu.
  defp insert(%DataLoad{} = data_load, overrides \\ %{}) do
    %{
      data_load_id: data_load.id,
      section: "IV",
      chapter: 22,
      kind: :chapter,
      number: "1",
      text: "1.-O presente Capítulo não compreende: a)A água do mar (posição 25.01);",
      sequence: 1
    }
    |> Map.merge(Map.new(overrides))
    |> TipiNote.changeset()
    |> Repo.insert(mode: :savepoint)
  end

  describe "a citação é chave dentro de uma edição" do
    test "a mesma nota não entra duas vezes" do
      load = tipi_load()
      assert {:ok, _} = insert(load)

      assert {:error, changeset} = insert(load, %{sequence: 2, text: "outro texto"})
      assert errors_on(changeset) != %{}
    end

    test "tipos diferentes com o mesmo número convivem" do
      # "Capítulo 22, Nota 1" e "Capítulo 22, Nota de subposição 1" são notas
      # distintas — é o `kind` que as separa.
      load = tipi_load()

      assert {:ok, _} = insert(load, %{kind: :chapter, number: "1"})
      assert {:ok, _} = insert(load, %{kind: :subheading, number: "1", sequence: 2})
      assert {:ok, _} = insert(load, %{kind: :complementary, number: "22-1", sequence: 3})
    end

    test "capítulos diferentes com o mesmo número convivem" do
      load = tipi_load()

      assert {:ok, _} = insert(load, %{chapter: 22})
      assert {:ok, _} = insert(load, %{chapter: 85, number: "1", sequence: 2})
    end

    test "duas notas de seção com o mesmo número colidem, apesar do capítulo nulo" do
      # É o teste do `nulls_distinct: false`. Sem ele, o Postgres trataria os
      # dois `chapter` nulos como distintos e as duas linhas passariam — e a
      # citação "Seção IV, Nota 1" deixaria de identificar uma nota.
      load = tipi_load()

      assert {:ok, _} = insert(load, %{kind: :section, chapter: nil, number: "1"})

      assert {:error, changeset} =
               insert(load, %{kind: :section, chapter: nil, number: "1", sequence: 2})

      assert errors_on(changeset) != %{}
    end

    test "a mesma nota em edições diferentes é permitida" do
      previous = tipi_load(%{downloaded_at: @previous_datetime})
      current = tipi_load(%{downloaded_at: @current_datetime})

      assert {:ok, _} = insert(previous, %{text: "redação antiga"})
      assert {:ok, _} = insert(current, %{text: "redação nova"})
    end
  end

  describe "uma nota tem de se localizar" do
    test "sem seção nem capítulo é recusada" do
      # Uma nota que não se localiza não serve para citar, que é a única coisa
      # que ela existe para fazer.
      assert {:error, changeset} = insert(tipi_load(), %{section: nil, chapter: nil})

      assert errors_on(changeset).chapter != []
    end

    test "só com seção basta" do
      assert {:ok, _} = insert(tipi_load(), %{kind: :section, chapter: nil})
    end

    test "só com capítulo basta" do
      assert {:ok, _} = insert(tipi_load(), %{section: nil})
    end
  end

  describe "citation/1" do
    test "formata cada tipo como um profissional citaria" do
      note = fn attrs -> struct(%TipiNote{}, attrs) end

      assert TipiNote.citation(note.(%{kind: :chapter, chapter: 22, number: "1"})) ==
               "Capítulo 22, Nota 1"

      assert TipiNote.citation(note.(%{kind: :section, section: "VI", number: "1"})) ==
               "Seção VI, Nota 1"

      assert TipiNote.citation(note.(%{kind: :subheading, chapter: 22, number: "1"})) ==
               "Capítulo 22, Nota de subposição 1"

      assert TipiNote.citation(note.(%{kind: :complementary, chapter: 22, number: "22-1"})) ==
               "Capítulo 22, NC 22-1"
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
