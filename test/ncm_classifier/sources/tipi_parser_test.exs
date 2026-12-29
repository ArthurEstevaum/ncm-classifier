defmodule NcmClassifier.Sources.TipiParserTest do
  @moduledoc """
  O parser da TIPI é função pura sobre bytes de `.docx`: abre o zip, varre o
  XML, devolve linhas de domínio. Nada de banco, nada de rede.

  É o único lugar que conhece a forma do documento — a tabela por capítulo, a
  célula partida em vários runs, a vírgula decimal e a marca `NT`.
  """

  use ExUnit.Case, async: true

  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Sources.TipiParser

  describe "parse_header/1" do
    test "extrai o decreto que instituiu a tabela" do
      assert {:ok, header} = TipiParser.parse_header(tipi_docx())
      assert header.declared_act == "Decreto nº 11.158, de 29 de julho de 2022"
    end

    test "coleta os atos de alteração espalhados pelo documento" do
      # No arquivo real eles aparecem como anotações nas linhas que cada ato
      # modificou. O conjunto é a impressão digital da edição — e é derivado do
      # conteúdo, não copiado da página da Receita.
      docx =
        tipi_docx(
          extra_body:
            notes_table([
              {"a)", "Alterado pelo Decreto nº 12.549, de 10 de julho de 2025"},
              {"b)",
               "Alterado pelo Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026"}
            ])
        )

      assert {:ok, header} = TipiParser.parse_header(docx)

      assert "Decreto nº 12.549, de 10 de julho de 2025" in header.amending_acts

      assert "Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026" in header.amending_acts
    end

    test "não repete um ato citado em várias linhas" do
      repeated = "Alterado pelo Decreto nº 12.549, de 10 de julho de 2025"

      docx =
        tipi_docx(extra_body: notes_table([{"a)", repeated}, {"b)", repeated}, {"c)", repeated}]))

      assert {:ok, header} = TipiParser.parse_header(docx)

      assert Enum.count(
               header.amending_acts,
               &(&1 == "Decreto nº 12.549, de 10 de julho de 2025")
             ) ==
               1
    end

    test "recusa documento sem o ato instituidor" do
      assert {:error, {:malformed_header, :establishing_act, _}} =
               TipiParser.parse_header(tipi_docx(title: "Alguma outra coisa"))
    end

    test "recusa bytes que não são um docx" do
      assert {:error, {:malformed_docx, _}} = TipiParser.parse_header("isto não é um zip")
    end

    test "a vigência é o máximo das datas, não o último ato citado" do
      # A ordem é a do documento, não a cronológica: no arquivo real o último
      # ato anotado é de abril de 2025, mais de um ano atrás do mais recente.
      # `List.last/1` daria a edição errada.
      docx =
        tipi_docx(
          extra_body:
            notes_table([
              {"a)",
               "Alterado pelo Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026"},
              {"b)", "Alterado pelo Decreto nº 12.435, de 15 de abril de 2025"}
            ])
        )

      assert {:ok, header} = TipiParser.parse_header(docx)

      assert List.last(header.amending_acts) == "Decreto nº 12.435, de 15 de abril de 2025"
      assert header.valid_from == ~D[2026-09-22]
    end

    test "diz de qual ato a vigência saiu" do
      # Sem a citação, "vale desde 2026-09-22" é afirmação sem como conferir — e
      # para uma vigência inferida é o que separa conclusão auditável de palpite
      # com cara de fato. O ato é o que *venceu o máximo*, não o último citado.
      docx =
        tipi_docx(
          extra_body:
            notes_table([
              {"a)",
               "Alterado pelo Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026"},
              {"b)", "Alterado pelo Decreto nº 12.435, de 15 de abril de 2025"}
            ])
        )

      assert {:ok, header} = TipiParser.parse_header(docx)

      assert header.valid_from == ~D[2026-09-22]

      assert header.valid_from_act ==
               "Ato Declaratório Executivo RFB nº 5, de 22 de setembro de 2026"
    end

    test "a vigência vem marcada como inferida" do
      # A TIPI não declara vigência nenhuma; esta data foi concluída a partir
      # dos atos. Quem lê a resposta precisa poder distinguir as duas coisas.
      assert {:ok, header} = TipiParser.parse_header(tipi_docx())
      assert header.valid_from_basis == :inferred
    end

    test "lê mês por extenso com acento" do
      docx =
        tipi_docx(
          extra_body:
            notes_table([{"a)", "Alterado pelo Decreto nº 12.000, de 3 de março de 2026"}])
        )

      assert {:ok, header} = TipiParser.parse_header(docx)
      assert header.valid_from == ~D[2026-03-03]
    end

    test "recusa ato cuja data não se resolve" do
      # Pular o ato subestimaria a vigência e faria a API responder a partir de
      # uma edição mais antiga, em silêncio. Melhor recusar a carga inteira.
      for texto <- [
            "Alterado pelo Decreto nº 12.000, de 10 de brumário de 2026",
            "Alterado pelo Decreto nº 12.000, de 31 de fevereiro de 2026"
          ] do
        docx = tipi_docx(extra_body: notes_table([{"a)", texto}]))

        assert {:error, {:malformed_header, :act_date, _}} = TipiParser.parse_header(docx),
               "deveria recusar: #{texto}"
      end
    end

    test "recusa documento em que nenhum ato tem data" do
      # Uma edição que não se situa no tempo não serve para responder por data,
      # e um `valid_from` nulo sumiria calado de todo `valid_from <= $1`.
      assert {:error, {:malformed_header, :no_act_dates, "Decreto nº 11.158/2022"}} =
               TipiParser.parse_header(tipi_docx(title: "(Aprovada pelo Decreto nº 11.158/2022)"))
    end
  end

  describe "parse_rates/2 — a linha produzida" do
    test "devolve capítulo, código normalizado, descrição e alíquota" do
      assert {:ok, rows} = TipiParser.parse_rates(tipi_docx(), [22])

      assert [position, mineral, ex, other] = rows

      assert position.chapter == 22
      assert position.code == "2201"
      assert position.kind == :code
      assert position.rate == nil

      assert mineral.code == "22011000"
      assert mineral.rate == {:percent, Decimal.new("2.6")}

      assert ex.kind == :continuation
      assert ex.code == nil
      assert ex.rate == :not_taxed

      assert other.code == "22019000"
      assert other.rate == {:percent, Decimal.new("0")}
    end

    test "pendura a continuação no código que a precede" do
      assert {:ok, rows} = TipiParser.parse_rates(tipi_docx(), [22])

      ex = Enum.find(rows, &(&1.kind == :continuation))

      assert ex.parent_code == "22011000"
      assert String.starts_with?(ex.description, "Ex 01")
    end

    test "pula o cabeçalho que se repete a cada página" do
      assert {:ok, rows} = TipiParser.parse_rates(tipi_docx(), [22])

      refute Enum.any?(rows, &(&1.description == "DESCRIÇÃO"))
    end

    test "concatena todos os runs de uma célula" do
      # O Word parte o texto a cada mudança de formatação. No arquivo real isso
      # afeta uma célula em seis; pegar só o primeiro `<w:t>` truncaria 16% do
      # documento. Este é o teste que impede essa regressão.
      docx =
        tipi_docx(
          chapters: [
            {22,
             [
               {"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"},
               {"2201.10.00", ["-Águas ", "minerais", " e gaseificadas"], ["2", ",", "6"]}
             ]}
          ]
        )

      assert {:ok, [row]} = TipiParser.parse_rates(docx, [22])

      assert row.description == "-Águas minerais e gaseificadas"
      assert row.rate == {:percent, Decimal.new("2.6")}
    end
  end

  describe "parse_rates/2 — seleção de capítulos" do
    defp two_chapters do
      rows = fn code -> [{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {code, "x", "5"}] end
      tipi_docx(chapters: [{22, rows.("2201")}, {85, rows.("8501")}, {97, rows.("9701")}])
    end

    test "traz só os capítulos pedidos" do
      assert {:ok, rows} = TipiParser.parse_rates(two_chapters(), [22, 85])

      assert Enum.map(rows, & &1.chapter) == [22, 85]
    end

    test "`:all` traz todos" do
      assert {:ok, rows} = TipiParser.parse_rates(two_chapters(), :all)

      assert Enum.map(rows, & &1.chapter) == [22, 85, 97]
    end

    test "capítulo pedido que não existe devolve lista vazia" do
      assert {:ok, []} = TipiParser.parse_rates(two_chapters(), [99])
    end

    test "ignora tabelas que não têm três colunas" do
      # As de duas colunas são notas e legendas; não são a tabela de alíquotas.
      docx = tipi_docx(extra_body: notes_table([{"a)", "uma nota qualquer"}]))

      assert {:ok, rows} = TipiParser.parse_rates(docx, :all)

      refute Enum.any?(rows, &(&1.description == "uma nota qualquer"))
    end
  end

  describe "parse_rates/2 — as marcas da coluna de alíquota" do
    defp rate_of(raw) do
      docx =
        tipi_docx(
          chapters: [{22, [{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"2201.10.00", "x", raw}]}]
        )

      case TipiParser.parse_rates(docx, [22]) do
        {:ok, [row]} -> row.rate
        other -> other
      end
    end

    test "NT é não-tributado, e não zero" do
      # Zero é incidência com alíquota nula; NT é produto fora do campo de
      # incidência. Colapsar os dois apagaria uma distinção normativa.
      assert rate_of("NT") == :not_taxed
      assert rate_of("0") == {:percent, Decimal.new("0")}
      refute rate_of("NT") == rate_of("0")
    end

    test "vírgula é separador decimal" do
      assert rate_of("3,25") == {:percent, Decimal.new("3.25")}
      assert rate_of("9,75") == {:percent, Decimal.new("9.75")}
    end

    test "inteiro sem vírgula também é alíquota" do
      assert rate_of("13") == {:percent, Decimal.new("13")}
    end

    test "alíquotas de três dígitos existem" do
      # A maior do arquivo real é 961%. É o que exigiu `numeric(6,2)` no schema.
      assert rate_of("961") == {:percent, Decimal.new("961")}
    end

    test "célula vazia é ausência de alíquota, não zero" do
      assert rate_of("") == nil
    end

    test "recusa alíquota que não é número nem marca conhecida" do
      assert {:error, {:malformed_row, 22, "2201.10.00", {:invalid_rate, "kPa"}}} =
               rate_of("kPa")
    end
  end

  describe "parse_rates/2 — o que aborta" do
    test "linha com menos células do que a tabela declara" do
      # `gridSpan` e `vMerge` produzem isso. São 76 no arquivo real e nenhuma
      # cai nos capítulos 22 e 85 — mas alinhar coluna por posição numa linha
      # mesclada daria alíquota errada em silêncio, então falha alto.
      docx =
        tipi_docx(
          chapters: [{22, [{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}]}],
          extra_body: "#{paragraph_capitulo(22)}#{merged_row_table(["2201", "mesclada"])}"
        )

      assert {:error, {:unexpected_row_shape, 22, 2, _}} = TipiParser.parse_rates(docx, [22])
    end

    test "código que não é numérico" do
      docx =
        tipi_docx(chapters: [{22, [{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"22.X1", "x", "5"}]}])

      assert {:error, {:malformed_row, 22, "22.X1", {:invalid_code, "22.X1"}}} =
               TipiParser.parse_rates(docx, [22])
    end

    test "bytes que não são um docx" do
      assert {:error, {:malformed_docx, _}} = TipiParser.parse_rates(<<0, 1, 2>>, :all)
    end
  end

  describe "contra o arquivo real" do
    @describetag :real_file

    test "extrai os capítulos 22 e 85 do DOCX publicado pela Receita" do
      path =
        System.get_env("TIPI_FILE") ||
          flunk("defina TIPI_FILE com o caminho do tipi.docx baixado da Receita")

      docx = File.read!(path)

      assert {:ok, header} = TipiParser.parse_header(docx)
      assert header.declared_act =~ "Decreto"
      assert length(header.amending_acts) > 5

      # A vigência inferida não pode ser anterior ao ato mais recente nem
      # posterior ao dia de hoje — uma edição não incorpora o futuro.
      assert header.valid_from_basis == :inferred
      assert Date.compare(header.valid_from, ~D[2025-01-01]) == :gt
      assert Date.compare(header.valid_from, Date.utc_today()) != :gt

      # E o ato citado é um dos que o próprio documento traz, com o ano da data.
      assert header.valid_from_act in header.amending_acts
      assert header.valid_from_act =~ Integer.to_string(header.valid_from.year)

      assert {:ok, rows} = TipiParser.parse_rates(docx, [22, 85])

      assert Enum.map(rows, & &1.chapter) |> Enum.uniq() |> Enum.sort() == [22, 85]
      assert length(rows) > 1_000

      # Toda continuação tem um código pai: um Ex-tarifário solto não faria
      # sentido, e se aparecer um é notícia sobre a fonte.
      continuations = Enum.filter(rows, &(&1.kind == :continuation))
      assert continuations != []
      assert Enum.all?(continuations, &(&1.parent_code != nil))

      # E as três naturezas de alíquota coexistem no recorte escolhido, que é o
      # motivo de os capítulos 22 e 85 terem sido escolhidos.
      kinds = rows |> Enum.map(& &1.rate) |> Enum.map(&rate_kind/1) |> Enum.uniq() |> Enum.sort()
      assert kinds == [:none, :not_taxed, :percent]
    end

    defp rate_kind({:percent, _}), do: :percent
    defp rate_kind(:not_taxed), do: :not_taxed
    defp rate_kind(nil), do: :none
  end

  defp paragraph_capitulo(n), do: "<w:p><w:pPr/><w:r><w:t>Capítulo #{n}</w:t></w:r></w:p>"
end
