defmodule NcmClassifier.Retrieval.IndexationWorkerTest do
  @moduledoc """
  O worker que monta o corpus.

  O que importa aqui não é "indexou": é que **rodar de novo não faz mal**, porque
  é essa propriedade que permite dois gatilhos — o elo da ingestão e a varredura
  do cron — conviverem sem coordenação nenhuma.
  """

  use NcmClassifier.DataCase, async: true
  use Oban.Testing, repo: NcmClassifier.Repo

  import NcmClassifier.SourcesFixtures
  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Retrieval.{Chunk, IndexationWorker}
  alias NcmClassifier.Sources.DataLoad

  defp ncm_load(attrs \\ %{}), do: completed_data_load_fixture(Map.merge(%{source: :ncm}, attrs))

  defp chunk_count, do: Repo.aggregate(Chunk, :count)

  describe "perform/1" do
    test "indexa a carga pendente e a carimba" do
      load = ncm_load()
      ncm_code_fixture(load, %{code: "01", description: "Animais vivos."})

      assert {:ok, {:indexed, 1}} = perform_job(IndexationWorker, %{})

      assert chunk_count() == 1
      assert %DateTime{} = Repo.get!(DataLoad, load.id).indexed_at
    end

    test "indexa várias pendentes, da mais antiga para a mais nova" do
      antiga = ncm_load(%{downloaded_at: ~U[2026-01-01 00:00:00Z]})
      ncm_code_fixture(antiga, %{code: "01", description: "Animais vivos."})

      nova = ncm_load(%{downloaded_at: ~U[2026-12-01 00:00:00Z]})
      ncm_code_fixture(nova, %{code: "01", description: "Animais vivos."})

      assert {:ok, {:indexed, 2}} = perform_job(IndexationWorker, %{})
      assert chunk_count() == 2
    end

    test "rodar de novo não duplica nem falha" do
      # É a propriedade que faz o elo e a varredura conviverem: os dois podem
      # disparar, e o segundo não tem o que fazer.
      load = ncm_load()
      ncm_code_fixture(load, %{code: "01", description: "Animais vivos."})

      assert {:ok, {:indexed, 1}} = perform_job(IndexationWorker, %{})
      assert {:ok, :nothing_to_index} = perform_job(IndexationWorker, %{})

      assert chunk_count() == 1
    end

    test "sem nada pendente é sucesso, não erro" do
      # "Nada a fazer" é desfecho normal desta varredura — ela roda todo dia.
      assert {:ok, :nothing_to_index} = perform_job(IndexationWorker, %{})
    end

    test "não toca em carga incompleta" do
      aberta = data_load_fixture(%{source: :ncm})
      ncm_code_fixture(aberta, %{code: "01", description: "Animais vivos."})

      assert {:ok, :nothing_to_index} = perform_job(IndexationWorker, %{})
      assert chunk_count() == 0
      assert Repo.get!(DataLoad, aberta.id).indexed_at == nil
    end

    test "fonte sem estratégia de indexação não trava a varredura" do
      # Uma carga de NESH pendente faria `index_load/1` devolver
      # `{:source_not_indexable, :nesh}`. Se ela entrasse na varredura, **toda**
      # execução abortaria nela e nenhuma carga de NCM seria indexada nunca mais.
      completed_data_load_fixture(%{source: :nesh})

      load = ncm_load()
      ncm_code_fixture(load, %{code: "01", description: "Animais vivos."})

      assert {:ok, {:indexed, 1}} = perform_job(IndexationWorker, %{})
      assert chunk_count() == 1
    end

    test "indexa TIPI e NCM na mesma passada" do
      ncm = ncm_load()
      ncm_code_fixture(ncm, %{code: "01", description: "Animais vivos."})

      tipi = tipi_load_fixture()
      tipi_note_fixture(tipi)

      assert {:ok, {:indexed, 2}} = perform_job(IndexationWorker, %{})
      assert chunk_count() == 2
    end
  end

  describe "unicidade" do
    test "dois enfileiramentos viram um job" do
      # Cron e elo da ingestão podem disparar juntos. O que se quer é um job
      # esperando, não dois fazendo a mesma varredura.
      assert {:ok, primeiro} = %{} |> IndexationWorker.new() |> Oban.insert()
      assert {:ok, segundo} = %{} |> IndexationWorker.new() |> Oban.insert()

      assert primeiro.id == segundo.id
      assert segundo.conflict?
    end
  end
end
