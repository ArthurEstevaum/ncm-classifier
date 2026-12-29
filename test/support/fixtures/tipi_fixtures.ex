defmodule NcmClassifier.TipiFixtures do
  @moduledoc """
  Monta DOCX mínimos em memória para os testes da TIPI.

  O parser recebe bytes de `.docx`, então a fixture precisa produzir um zip de
  verdade com `word/document.xml` dentro. Vale o trabalho: é o que permite
  controlar a forma das tabelas — número de colunas, células com vários runs,
  linhas com menos células do que a tabela declara — em vez de depender de
  encontrar cada caso no arquivo real de 1,5 MB.

  ## A API

      tipi_docx(
        chapters: [
          {22, [
            {"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"},
            {"2201", "Águas", ""},
            {"2201.10.00", "-Águas minerais", "2,6"},
            {"", "Ex 01 - em recipientes", "NT"}
          ]}
        ]
      )

  Uma célula pode ser uma **lista** de strings, e então sai como vários `<w:t>` —
  que é como o Word quebra texto a cada mudança de formatação, e o caso que
  afeta uma célula em seis no arquivo real.
  """

  alias NcmClassifier.Repo
  alias NcmClassifier.Sources.DataLoad
  alias NcmClassifier.Taxation.{TipiEntry, TipiNote}

  @title "(Aprovada pelo Decreto nº 11.158, de 29 de julho de 2022)"

  @default_rows [
    {"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"},
    {"2201", "Águas, incluindo as águas minerais", ""},
    {"2201.10.00", "-Águas minerais e águas gaseificadas", "2,6"},
    {"", "Ex 01 - Águas minerais naturais", "NT"},
    {"2201.90.00", "-Outros", "0"}
  ]

  @doc """
  Os bytes de um `.docx` com o corpo pedido.
  """
  def tipi_docx(opts \\ []) do
    title = Keyword.get(opts, :title, @title)
    chapters = Keyword.get(opts, :chapters, [{22, @default_rows}])
    extra = Keyword.get(opts, :extra_body, "")

    body =
      [paragraph(title), extra | Enum.map(chapters, &chapter/1)]
      |> Enum.join("\n")

    document(body)
  end

  @doc """
  Um `%Snapshot{}` da TIPI como o adapter o produziria, sem rede.

  Aceita as mesmas opções de `tipi_docx/1` para moldar o documento, mais
  qualquer campo da struct.
  """
  def tipi_snapshot_fixture(opts \\ []) do
    {struct_fields, docx_opts} =
      Keyword.split(opts, [:source, :source_url, :body, :byte_size, :checksum, :downloaded_at])

    body = Keyword.get_lazy(struct_fields, :body, fn -> tipi_docx(docx_opts) end)

    struct(
      %NcmClassifier.Sources.Snapshot{
        source: :tipi,
        source_url: "https://example.test/tipi.docx",
        body: body,
        byte_size: byte_size(body),
        checksum: "tipi-checksum-#{System.unique_integer([:positive])}",
        downloaded_at: DateTime.utc_now() |> DateTime.truncate(:second)
      },
      struct_fields
    )
  end

  @doc """
  Uma carga **concluída** da TIPI, com vigência.

  O `valid_from` é obrigatório na prática: `Taxation.load_for/2` filtra por
  `valid_from <= data`, e `NULL <= $1` é `NULL`, então carga sem vigência nunca
  responde por data nenhuma. A base acompanha porque o banco exige as duas
  juntas — data sem base não diz se dá para confiar nela.
  """
  def tipi_load_fixture(attrs \\ %{}) do
    %{
      source: :tipi,
      source_url: "https://example.test/tipi.docx",
      declared_act: "Decreto nº 11.158, de 29 de julho de 2022",
      declared_valid_on: nil,
      valid_from: ~D[2026-09-22],
      valid_from_basis: :inferred,
      valid_from_act: "Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026"
    }
    |> Map.merge(Map.new(attrs))
    |> NcmClassifier.SourcesFixtures.completed_data_load_fixture()
  end

  @doc """
  Um lançamento da TIPI dentro de uma carga.

  O padrão é `22011000` a 2,60% — alíquota positiva, para que os testes dos
  outros dois estados (`not_taxed` e sem alíquota própria) precisem pedir
  explicitamente o que querem.
  """
  def tipi_entry_fixture(%DataLoad{} = data_load, attrs \\ %{}) do
    {:ok, tipi_entry} =
      %{
        data_load_id: data_load.id,
        chapter: 22,
        code: "22011000",
        parent_code: nil,
        description: "-Águas minerais e águas gaseificadas",
        rate: Decimal.new("2.60"),
        not_taxed: false,
        sequence: 1
      }
      |> Map.merge(Map.new(attrs))
      |> TipiEntry.changeset()
      |> Repo.insert()

    tipi_entry
  end

  @doc """
  Uma nota da TIPI dentro de uma carga.

  Nota de seção se pede com `kind: :section, chapter: nil` — é a combinação que
  o `Taxation` deixa de fora ao filtrar por capítulo.
  """
  def tipi_note_fixture(%DataLoad{} = data_load, attrs \\ %{}) do
    {:ok, tipi_note} =
      %{
        data_load_id: data_load.id,
        section: "IV",
        chapter: 22,
        kind: :chapter,
        number: "1",
        text: "1.-O presente Capítulo não compreende: a)A água do mar (posição 25.01);",
        sequence: 1
      }
      |> Map.merge(Map.new(attrs))
      |> TipiNote.changeset()
      |> Repo.insert()

    tipi_note
  end

  @doc """
  Um parágrafo solto, para montar corpos com estruturas que `tipi_docx/1` não
  prevê — um capítulo sem marcador, um sumário, uma anotação de alteração.
  """
  def paragraph(text), do: "<w:p><w:pPr/>#{run(text)}</w:p>"

  @doc """
  Uma tabela de alíquotas: três colunas abrindo com o cabeçalho `NCM`, que é o
  que a identifica como tal. Largura não serve de discriminador — há tabelas de
  critérios técnicos com três colunas que não são de alíquota.
  """
  def rate_table(rows) do
    cells = Enum.map_join(rows, "\n", fn {a, b, c} -> row([a, b, c]) end)
    "<w:tbl>#{grid(3)}#{cells}</w:tbl>"
  end

  @doc """
  Uma tabela de duas colunas, como as de notas — o parser deve ignorá-las.
  """
  def notes_table(rows) do
    cells = Enum.map_join(rows, "\n", fn {a, b} -> row([a, b]) end)
    "<w:tbl><w:tblGrid><w:gridCol/><w:gridCol/></w:tblGrid>#{cells}</w:tbl>"
  end

  @doc """
  Uma tabela de alíquotas (com o cabeçalho `NCM`, que é o que a identifica) cuja
  linha tem menos células do que as três declaradas — o que `gridSpan` e
  `vMerge` produzem no arquivo real.
  """
  def merged_row_table(cell_texts) do
    header = row(["NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"])
    "<w:tbl>#{grid(3)}#{header}#{row(cell_texts)}</w:tbl>"
  end

  defp chapter({number, rows}) do
    paragraph("Capítulo #{number}") <> rate_table(rows)
  end

  defp grid(n), do: "<w:tblGrid>#{String.duplicate("<w:gridCol/>", n)}</w:tblGrid>"

  defp row(cell_texts), do: "<w:tr>#{Enum.map_join(cell_texts, &cell/1)}</w:tr>"

  defp cell(texts) when is_list(texts),
    do: "<w:tc><w:tcPr/><w:p>#{Enum.map_join(texts, &run/1)}</w:p></w:tc>"

  defp cell(text), do: cell([text])

  defp run(text), do: "<w:r><w:rPr/><w:t>#{escape(text)}</w:t></w:r>"

  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp document(body) do
    xml = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:body>#{body}</w:body>
    </w:document>
    """

    {:ok, {_name, bytes}} =
      :zip.create(~c"tipi.docx", [{~c"word/document.xml", xml}], [:memory])

    bytes
  end
end
