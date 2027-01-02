defmodule NcmClassifier.Retrieval.ChunkTest do
  @moduledoc """
  A costura entre o schema e a migration dos chunks.

  O invariante que importa aqui é o da **edição**: a chave estrangeira é composta
  com `data_load_id`, então um chunk de uma edição apontando para a linha de outra
  não é um erro que se checa — é estado que o banco recusa representar. É o modo
  de falha central deste projeto, e é o único teste em que ele aparece como
  impossibilidade em vez de disciplina.
  """

  use NcmClassifier.DataCase, async: true

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Retrieval.Chunk
  alias NcmClassifier.Sources.DataLoad

  defp ncm_load, do: completed_data_load_fixture(%{source: :ncm})

  # `mode: :savepoint` porque violação de constraint aborta a transação que o
  # Sandbox já abriu.
  defp insert(attrs) do
    %{citation: "NCM 0101.21.00", content: "Animais vivos. > Reprodutores de raça pura"}
    |> Map.merge(Map.new(attrs))
    |> Chunk.changeset()
    |> Repo.insert(mode: :savepoint)
  end

  describe "a referência é de exatamente uma linha" do
    test "um código NCM basta" do
      load = ncm_load()
      code = ncm_code_fixture(load)

      assert {:ok, _} = insert(%{data_load_id: load.id, ncm_code_id: code.id})
    end

    test "uma nota da TIPI basta" do
      load = tipi_load_fixture()
      note = tipi_note_fixture(load)

      assert {:ok, _} =
               insert(%{
                 data_load_id: load.id,
                 tipi_note_id: note.id,
                 citation: "Capítulo 22, Nota 1"
               })
    end

    test "nenhuma referência é recusada" do
      assert {:error, changeset} = insert(%{data_load_id: ncm_load().id})
      assert errors_on(changeset).ncm_code_id != []
    end

    test "duas referências são recusadas" do
      # Um chunk com duas origens não tem citação única, e a citação é a única
      # coisa que ele existe para carregar.
      load = ncm_load()
      code = ncm_code_fixture(load)
      tipi_load = tipi_load_fixture()
      note = tipi_note_fixture(tipi_load)

      assert {:error, changeset} =
               insert(%{data_load_id: load.id, ncm_code_id: code.id, tipi_note_id: note.id})

      assert errors_on(changeset).ncm_code_id != []
    end
  end

  describe "o chunk e a linha são da mesma edição" do
    test "apontar para a linha de outra carga é recusado pelo banco" do
      nova = ncm_load()

      antiga =
        completed_data_load_fixture(%{source: :ncm, downloaded_at: ~U[2026-01-01 00:00:00Z]})

      code_antigo = ncm_code_fixture(antiga)

      assert {:error, changeset} =
               insert(%{data_load_id: nova.id, ncm_code_id: code_antigo.id})

      assert errors_on(changeset).ncm_code_id != []
    end

    test "a mesma linha na carga dela é aceita" do
      antiga =
        completed_data_load_fixture(%{source: :ncm, downloaded_at: ~U[2026-01-01 00:00:00Z]})

      code_antigo = ncm_code_fixture(antiga)

      assert {:ok, _} = insert(%{data_load_id: antiga.id, ncm_code_id: code_antigo.id})
    end
  end

  describe "uma linha não é indexada duas vezes" do
    test "o mesmo código não vira dois chunks" do
      # Dois chunks da mesma linha dobrariam o peso dela no ranqueamento — bug de
      # relevância que não levanta erro nenhum em tempo de busca.
      load = ncm_load()
      code = ncm_code_fixture(load)

      assert {:ok, _} = insert(%{data_load_id: load.id, ncm_code_id: code.id})

      assert {:error, changeset} =
               insert(%{data_load_id: load.id, ncm_code_id: code.id, content: "outro texto"})

      assert errors_on(changeset).ncm_code_id != []
    end
  end

  describe "conteúdo vazio" do
    test "só espaço em branco é recusado" do
      # Unidade recuperável sem nada dentro: dependendo do ranqueador, não casa
      # com nada ou casa com tudo.
      load = ncm_load()
      code = ncm_code_fixture(load)

      assert {:error, changeset} =
               insert(%{data_load_id: load.id, ncm_code_id: code.id, content: "   "})

      assert errors_on(changeset).content != []
    end
  end

  describe "content_tsv" do
    test "é gerada pelo banco e não existe no schema" do
      # A ausência do campo no schema é o que garante que `content` e
      # `content_tsv` nunca discordem: não há caminho para escrever uma sem a
      # outra.
      refute :content_tsv in Chunk.__schema__(:fields)

      load = ncm_load()
      code = ncm_code_fixture(load)
      assert {:ok, chunk} = insert(%{data_load_id: load.id, ncm_code_id: code.id})

      assert [%{tsv: tsv}] =
               Repo.all(
                 from c in "chunks",
                   where: c.id == ^chunk.id,
                   select: %{tsv: type(c.content_tsv, :string)}
               )

      assert tsv =~ "reprodutor"
      assert tsv =~ "anim"
    end
  end

  describe "foreign keys" do
    test "carga inexistente vira erro de changeset, não exceção" do
      load = ncm_load()
      code = ncm_code_fixture(load)

      assert {:error, changeset} =
               insert(%{data_load_id: load.id + 1_000, ncm_code_id: code.id})

      assert errors_on(changeset) != %{}
    end

    test "apagar a carga leva os chunks junto" do
      load = ncm_load()
      code = ncm_code_fixture(load)
      assert {:ok, _} = insert(%{data_load_id: load.id, ncm_code_id: code.id})

      Repo.delete!(Repo.get!(DataLoad, load.id))

      assert Repo.aggregate(Chunk, :count) == 0
    end
  end
end
