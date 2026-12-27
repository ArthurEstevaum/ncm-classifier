defmodule NcmClassifier.Sources do
  @moduledoc """
  Módulo responsável pela ingestão dos dados de diferentes fontes, como NCM, TIPI e NESH
  """

  import Ecto.Query

  alias NcmClassifier.Sources.{Snapshot, DataLoad, NcmParser}
  alias NcmClassifier.Nomenclature.{NcmCode, NcmCodeNormalizer}
  alias NcmClassifier.Repo

  @doc """
  Processa as cargas de dados NCM e persiste os códigos NCM
  """
  @spec ingest_ncm(Snapshot.t()) :: {:ok, DataLoad.t()} | {:error, term()}
  def ingest_ncm(%Snapshot{} = data_snapshot) do
    changeset =
      data_snapshot |> Map.from_struct() |> Map.delete(:payload) |> DataLoad.init_changeset()

    Repo.transact(fn ->
      with {:ok, data_load} <- insert_load(changeset),
           {:ok, ncm_entries} <-
             NcmParser.parse_rows(
               data_snapshot.payload,
               data_load.id,
               DateTime.utc_now() |> DateTime.truncate(:second)
             ) do
        record_count =
          Enum.chunk_every(ncm_entries, 1000)
          |> Enum.reduce(0, fn entries, acc ->
            {count, nil} = Repo.insert_all(NcmCode, entries)
            acc + count
          end)

        Repo.update(
          DataLoad.conclusion_changeset(data_load, %{
            record_count: record_count,
            completed_at: DateTime.utc_now() |> DateTime.truncate(:second)
          })
        )
      end
    end)
  end

  @doc """
  Retorna as informações mais recentes do código NCM provido.
  """
  @spec get_ncm_code(String.t(), Date.t()) :: {:ok, map()} | {:error, term()}
  def get_ncm_code(ncm_code, %Date{} = valid_on) do
    with {:ok, normalized_code} <- NcmCodeNormalizer.normalize_code(ncm_code),
         {:ok, current_load} <- current_load(:ncm) do
      query =
        from n in NcmCode,
          where:
            n.code == ^normalized_code and fragment("? @> ?::date", n.valid_period, ^valid_on) and
              n.data_load_id == ^current_load.id

      case Repo.one(query) do
        nil -> {:error, :not_found}
        found_code -> {:ok, %{ncm_code: found_code, data_load: current_load}}
      end
    end
  end

  @doc """
  Retorna a carga atual.
  """
  @spec current_load(atom()) :: {:ok, DataLoad.t()} | {:error, :no_data_loaded}
  def current_load(source) do
    query =
      from d in DataLoad,
        where: d.source == ^source and not is_nil(d.completed_at),
        order_by: [desc: d.downloaded_at],
        limit: 1

    case Repo.one(query) do
      nil -> {:error, :no_data_loaded}
      load -> {:ok, load}
    end
  end

  defp insert_load(changeset) do
    case Repo.insert(changeset) do
      {:ok, data_load} ->
        {:ok, data_load}

      {:error, %Ecto.Changeset{} = changeset} ->
        case changeset.errors[:checksum] do
          {_message, opts} ->
            if opts[:constraint] == :unique,
              do: {:error, :already_loaded},
              else: {:error, changeset}

          nil ->
            {:error, changeset}
        end
    end
  end
end
