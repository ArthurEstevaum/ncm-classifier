defmodule NcmClassifier.Sources do
  @moduledoc """
  Módulo responsável pela ingestão dos dados de diferentes fontes, como NCM, TIPI e NESH
  """

  import Ecto.Query

  alias NcmClassifier.Sources.{Snapshot, DataLoad, NcmParser, TipiParser}
  alias NcmClassifier.Nomenclature.{NcmCode, NcmCodeNormalizer}
  alias NcmClassifier.Repo
  alias NcmClassifier.Taxation.TipiEntry
  alias NcmClassifier.Taxation.TipiNote

  @doc """
  Processa uma carga de dados NCM e persiste os códigos.

  A decodificação e a leitura do cabeçalho acontecem **antes** da transação: não
  há razão para segurar uma conexão do banco enquanto 3 MB de JSON são parseados,
  e um arquivo malformado deve falhar sem nunca ter aberto carga.

  A proveniência declarada pelo arquivo (`declared_act`, `declared_valid_on`)
  vem do parser, não do snapshot — o snapshot só sabe o que foi baixado.
  """
  @spec ingest_ncm(Snapshot.t()) :: {:ok, DataLoad.t()} | {:error, term()}
  def ingest_ncm(%Snapshot{} = snapshot) do
    with {:ok, payload} <- NcmParser.decode(snapshot.body),
         {:ok, declared} <- NcmParser.parse_header(payload) do
      snapshot
      |> load_attrs(declared)
      |> DataLoad.init_changeset()
      |> persist(payload)
    end
  end

  defp load_attrs(%Snapshot{} = snapshot, declared) do
    snapshot
    |> Map.from_struct()
    |> Map.delete(:body)
    |> Map.merge(declared)
  end

  defp persist(changeset, payload) do
    Repo.transact(fn ->
      with {:ok, data_load} <- insert_load(changeset),
           {:ok, ncm_entries} <-
             NcmParser.parse_rows(
               payload,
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

  # O escopo da TIPI é parcial de propósito: dois capítulos com IPI variado
  # bastam para a tax engine e para a avaliação. É decisão do projeto, não da
  # execução — se um dia fizer sentido outro recorte, ele vira outra fonte, não
  # outra carga da mesma fonte. Caso contrário "a carga atual" deixaria de ter
  # resposta única: a mais recente poderia cobrir menos capítulos que a anterior.
  @tipi_chapters [22, 85]

  @doc """
  Processa uma carga da TIPI e persiste os lançamentos dos capítulos no escopo.

  Diferente da NCM, o parser da TIPI devolve resultado **de domínio**, não linhas
  de banco: a alíquota vem como `{:percent, Decimal}`, `:not_taxed` ou `nil`, que
  são três estados sobre duas colunas. Essa tradução é trabalho do contexto —
  mantê-la aqui é o que permite ao parser não conhecer o schema.

  Do cabeçalho vem também o `valid_from` da carga, inferido do máximo entre as
  datas dos atos de alteração, com `valid_from_basis: :inferred` ao lado. É o que
  permite resolver a edição de uma data passada sem fingir que `downloaded_at` é
  vigência — `downloaded_at` é quando o sistema soube, não quando a norma valia.
  """
  @spec ingest_tipi(Snapshot.t()) :: {:ok, DataLoad.t()} | {:error, term()}
  def ingest_tipi(%Snapshot{} = snapshot) do
    with {:ok, declared} <- TipiParser.parse_header(snapshot.body),
         {:ok, entries} <- TipiParser.parse_rates(snapshot.body, @tipi_chapters),
         {:ok, notes} <- TipiParser.parse_notes(snapshot.body) do
      snapshot
      |> load_attrs(declared)
      |> DataLoad.init_changeset()
      |> persist_tipi(entries, notes)
    end
  end

  defp persist_tipi(changeset, entries, notes) do
    Repo.transact(fn ->
      with {:ok, data_load} <- insert_load(changeset) do
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        # As alíquotas são parciais por escopo; as notas são completas. O motivo
        # não é economia — são pouco mais de 500 notas. É que metade do valor de
        # uma nota está no que ela *aponta*: a exclusão "A água do mar (posição
        # 25.01)" só resolve se a nota do capítulo 25 também estiver no índice.
        written =
          write_rows(TipiEntry, entries, &to_entry_row(&1, data_load.id, &2, now)) +
            write_rows(TipiNote, notes, &to_note_row(&1, data_load.id, &2, now))

        Repo.update(
          DataLoad.conclusion_changeset(data_load, %{
            record_count: written,
            completed_at: DateTime.utc_now() |> DateTime.truncate(:second)
          })
        )
      end
    end)
  end

  defp write_rows(schema, items, to_row) do
    items
    |> Enum.with_index(1)
    |> Enum.map(fn {item, sequence} -> to_row.(item, sequence) end)
    |> Enum.chunk_every(1000)
    |> Enum.reduce(0, fn chunk, acc ->
      {count, nil} = Repo.insert_all(schema, chunk)
      acc + count
    end)
  end

  defp to_note_row(note, data_load_id, sequence, now) do
    %{
      data_load_id: data_load_id,
      section: note.section,
      chapter: note.chapter,
      kind: note.kind,
      number: note.number,
      text: note.text,
      sequence: sequence,
      inserted_at: now,
      updated_at: now
    }
  end

  # `kind` não vira coluna: `code IS NULL` já diz se a linha é continuação, e
  # dado derivável que pode divergir da derivação é passivo.
  defp to_entry_row(entry, data_load_id, sequence, now) do
    {rate, not_taxed} =
      case entry.rate do
        {:percent, decimal} -> {decimal, false}
        :not_taxed -> {nil, true}
        nil -> {nil, false}
      end

    %{
      data_load_id: data_load_id,
      chapter: entry.chapter,
      code: entry.code,
      parent_code: entry.parent_code,
      description: entry.description,
      rate: rate,
      not_taxed: not_taxed,
      sequence: sequence,
      inserted_at: now,
      updated_at: now
    }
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
