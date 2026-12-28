defmodule NcmClassifier.Nomenclature.NcmCodeTest do
  @moduledoc """
  Testa a **costura entre o schema e a migration**, não o changeset em si.

  O changeset é apenas o veículo: o que se verifica é que os nomes declarados
  em `exclusion_constraint/3` e `foreign_key_constraint/2` batem com as
  constraints que existem de fato no banco. Se não baterem, o Ecto levanta
  `Ecto.ConstraintError` em vez de produzir erro de validação — e esses dois
  arquivos são editados em momentos diferentes, por motivos diferentes, sem que
  nada mais no projeto confira que eles concordam.

  Daí a forma das asserções: sempre sobre `{:error, changeset}`, nunca sobre
  exceção. Um `assert_raise` passaria com o nome certo **ou** errado, e portanto
  não testaria nada sobre a costura.
  """

  use NcmClassifier.DataCase, async: true

  import NcmClassifier.SourcesFixtures

  alias NcmClassifier.Nomenclature.NcmCode
  alias NcmClassifier.Sources.NcmParser

  @previous_datetime ~U[2026-12-01 07:35:42Z]
  @current_datetime ~U[2026-12-26 07:35:42Z]

  defp insert(data_load, attrs) do
    data_load
    |> ncm_code_attrs(attrs)
    |> NcmCode.changeset()
    |> Repo.insert()
  end

  describe "exclusion constraint de vigência" do
    test "o mesmo código não pode ter vigências que se cruzam na mesma carga" do
      data_load = completed_data_load_fixture()
      ncm_code_fixture(data_load, valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31])

      assert {:error, changeset} =
               insert(data_load, valid_from: ~D[2026-06-01], valid_until: ~D[2027-06-01])

      assert errors_on(changeset).valid_period != []
    end

    test "vigências idênticas também são sobreposição" do
      # A constraint subsome unicidade: dois intervalos iguais se sobrepõem,
      # então não é preciso um índice único além dela.
      data_load = completed_data_load_fixture()
      ncm_code_fixture(data_load, valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31])

      assert {:error, changeset} =
               insert(data_load, valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31])

      assert errors_on(changeset).valid_period != []
    end

    test "vigências que apenas se encostam não se sobrepõem" do
      # Com intervalo semiaberto, um período que termina em 31/12 e outro que
      # começa em 01/01 se encaixam sem cruzar. É o caso que prova que a
      # constraint não é grosseira demais para representar sucessão de normas.
      data_load = completed_data_load_fixture()
      ncm_code_fixture(data_load, valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31])

      assert {:ok, _ncm_code} = insert(data_load, valid_from: ~D[2027-01-01], valid_until: nil)
    end

    test "a mesma sobreposição entre cargas diferentes é permitida" do
      # O par do primeiro teste. Sobreposição entre cargas é histórico legítimo,
      # e é o que torna possível perguntar o que o sistema sabia em cada edição.
      previous_load = completed_data_load_fixture(%{downloaded_at: @previous_datetime})
      current_load = completed_data_load_fixture(%{downloaded_at: @current_datetime})

      ncm_code_fixture(previous_load, valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31])

      assert {:ok, _ncm_code} =
               insert(current_load, valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31])
    end
  end

  describe "foreign key constraint" do
    test "uma carga inexistente vira erro de changeset, não exceção" do
      data_load = completed_data_load_fixture()

      attrs =
        data_load
        |> ncm_code_attrs()
        |> Map.put(:data_load_id, data_load.id + 1_000)

      assert {:error, changeset} = attrs |> NcmCode.changeset() |> Repo.insert()
      assert errors_on(changeset).data_load_id != []
    end
  end

  describe "ponte entre o parser e o changeset" do
    test "uma linha produzida pelo parse_rows/3 satisfaz o changeset" do
      # O `insert_all` da ingestão não roda changeset, então os dois caminhos
      # podem divergir em silêncio: um campo novo no schema que o parser não
      # produz, ou um campo obrigatório que ele deixou de produzir. Este é o
      # único teste que amarra os dois.
      data_load = completed_data_load_fixture()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      assert {:ok, [row]} = NcmParser.parse_rows(ncm_payload(), data_load.id, now)
      assert NcmCode.changeset(row).valid?
    end
  end
end
