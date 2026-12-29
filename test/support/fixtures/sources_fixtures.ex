defmodule NcmClassifier.SourcesFixtures do
  @moduledoc """
  Dados de apoio para os testes de `NcmClassifier.Sources`.

  Duas famílias, e a distinção importa:

    * `ncm_item/1` e `ncm_payload/2` devolvem o **dado cru da fonte**, com as
      chaves e o formato que a Receita publica. Servem ao parser, que recebe um
      mapa já decodificado.

    * `data_load_fixture/1` e companhia **persistem** registros. Servem a tudo
      que consulta.
  """

  alias NcmClassifier.DateRange
  alias NcmClassifier.Nomenclature.NcmCode
  alias NcmClassifier.Repo
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Sources.Snapshot

  ## Dado cru da fonte

  @doc """
  Um item da NCM no formato publicado: código pontuado, data `DD/MM/YYYY`,
  número e ano do ato como string.
  """
  def ncm_item(overrides \\ %{}) do
    Map.merge(
      %{
        "Codigo" => "0101.21.00",
        "Descricao" => "-- Reprodutores de raça pura",
        "Data_Inicio" => "01/04/2022",
        "Data_Fim" => "31/12/9999",
        "Tipo_Ato_Ini" => "Res Gecex",
        "Numero_Ato_Ini" => "272",
        "Ano_Ato_Ini" => "2021"
      },
      overrides
    )
  end

  @doc """
  O envelope do arquivo: cabeçalho com ato e vigência declarada, mais os itens.
  """
  def ncm_payload(items \\ [ncm_item()], overrides \\ %{}) do
    Map.merge(
      %{
        "Ato" => "Resolução Gecex nº 948/2026",
        "Data_Ultima_Atualizacao_NCM" => "Vigente em 23/12/2026",
        "Nomenclaturas" => items
      },
      overrides
    )
  end

  ## Registros persistidos

  @doc """
  Um `%Snapshot{}` como o adapter HTTP o produziria, sem tocar a rede.

  O `checksum` é único por chamada, para um teste não esbarrar na idempotência
  sem querer. Para testar justamente a reingestão, reutilize o mesmo snapshot.

  Os itens vão em `items:` e viram o `body` como JSON encodado — o Snapshot
  carrega bytes, não mapa. Qualquer campo da struct pode ser sobrescrito.

      snapshot_fixture(items: [ncm_item(%{"Codigo" => "01"})])
  """
  def snapshot_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)
    {items, attrs} = Map.pop(attrs, :items, [ncm_item()])

    body = Jason.encode!(ncm_payload(items))

    struct(
      %Snapshot{
        source: :ncm,
        source_url: "https://example.test/ncm.json",
        body: body,
        byte_size: byte_size(body),
        checksum: "checksum-#{System.unique_integer([:positive])}",
        downloaded_at: now()
      },
      attrs
    )
  end

  @doc """
  Uma carga **aberta** — sem `completed_at`.

  `Sources.current_load/1` não a enxerga de propósito: carga incompleta nunca é
  a verdade vigente. Use-a para testar justamente esse descarte.
  """
  def data_load_fixture(attrs \\ %{}) do
    {:ok, data_load} =
      %{
        source: :ncm,
        source_url: "https://example.test/ncm.json",
        downloaded_at: now(),
        checksum: "checksum-#{System.unique_integer([:positive])}",
        byte_size: 1_024,
        declared_act: "Resolução Gecex nº 948/2026",
        declared_valid_on: ~D[2026-12-23]
      }
      |> Map.merge(attrs)
      |> DataLoad.init_changeset()
      |> Repo.insert()

    data_load
  end

  @doc """
  Uma carga **concluída**, que é o que a maioria dos testes quer: é a única
  forma que a resolução de carga atual considera.

  `completed_at` e `record_count` são aceitos nos atributos — o primeiro
  importa para testar que a ordenação usa `downloaded_at` e não ele.
  """
  def completed_data_load_fixture(attrs \\ %{}) do
    {record_count, attrs} = Map.pop(attrs, :record_count, 1)
    {completed_at, attrs} = Map.pop(attrs, :completed_at, now())

    attrs
    |> data_load_fixture()
    |> DataLoad.conclusion_changeset(%{completed_at: completed_at, record_count: record_count})
    |> Repo.update!()
  end

  @doc """
  Um código NCM dentro de uma carga.

  A vigência se informa por **datas**, não por range: `valid_from` e
  `valid_until`, esta última `nil` para vigência aberta — que é o padrão, como
  são todos os códigos do arquivo real. A fixture monta o intervalo pelo mesmo
  `cast/1` que a ingestão usa, então os testes exercitam a convenção real em
  vez de reimplementá-la.

      ncm_code_fixture(load, valid_from: ~D[2026-01-01], valid_until: ~D[2026-12-31])

  Um `valid_period:` já construído ainda vence, para o caso raro de testar um
  intervalo que `cast/1` não produziria.
  """
  def ncm_code_fixture(%DataLoad{} = data_load, attrs \\ %{}) do
    {:ok, ncm_code} =
      data_load
      |> ncm_code_attrs(attrs)
      |> NcmCode.changeset()
      |> Repo.insert()

    ncm_code
  end

  @doc """
  Os atributos de um código NCM **sem inserir**.

  Existe separado de `ncm_code_fixture/2` porque aquela casa `{:ok, _}` e
  portanto não serve a teste de caminho de falha — e é justamente em falha que
  as constraints se testam.
  """
  def ncm_code_attrs(%DataLoad{} = data_load, attrs \\ %{}) do
    attrs = Map.new(attrs)
    {valid_from, attrs} = Map.pop(attrs, :valid_from, ~D[2022-04-01])
    {valid_until, attrs} = Map.pop(attrs, :valid_until, nil)
    {:ok, valid_period} = DateRange.cast({valid_from, valid_until})

    Map.merge(
      %{
        data_load_id: data_load.id,
        code: "01012100",
        description: "-- Reprodutores de raça pura",
        valid_period: valid_period,
        act_type: "Res Gecex",
        act_number: 272,
        act_year: 2021,
        payload: ncm_item()
      },
      attrs
    )
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
