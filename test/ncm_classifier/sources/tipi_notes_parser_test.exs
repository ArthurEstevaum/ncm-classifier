defmodule NcmClassifier.Sources.TipiNotesParserTest do
  @moduledoc """
  `parse_notes/1` extrai as regras que determinam a classificação.

  Está em arquivo próprio porque o que se testa aqui é outra travessia do mesmo
  documento, com outras decisões: onde uma nota começa e termina, a qual
  capítulo ela pertence quando o documento esquece de anunciá-lo, e o que fazer
  com repetição.
  """

  use ExUnit.Case, async: true

  import NcmClassifier.TipiFixtures

  alias NcmClassifier.Sources.TipiParser

  defp notes_of(opts), do: TipiParser.parse_notes(tipi_docx(opts))

  # Um capítulo completo: marcador, título, bloco de notas e a tabela de
  # alíquotas que o encerra — é a tabela que revela a qual capítulo as notas
  # pertencem.
  defp chapter_block(number, note_blocks, code \\ nil) do
    code = code || "#{number}01"

    paragraphs =
      ["Capítulo #{number}", "Título do capítulo #{number}" | note_blocks]
      |> Enum.map_join(&paragraph/1)

    paragraphs <> rate_table([{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {code, "x", "5"}])
  end

  describe "a unidade é a nota, não o parágrafo" do
    test "as alíneas entram no texto da nota que as abriu" do
      # `a) A água do mar (posição 25.01)` sozinho não significa nada; só vale
      # junto de `1.-O presente Capítulo não compreende:`.
      {:ok, [note]} =
        notes_of(
          chapters: [],
          extra_body:
            chapter_block(22, [
              "Notas.",
              "1.-O presente Capítulo não compreende:",
              "a)A água do mar (posição 25.01);",
              "b)As águas destiladas (posição 28.53);"
            ])
        )

      assert note.text =~ "não compreende"
      assert note.text =~ "água do mar (posição 25.01)"
      assert note.text =~ "águas destiladas (posição 28.53)"
    end

    test "um número novo abre uma nota nova" do
      {:ok, notes} =
        notes_of(
          chapters: [],
          extra_body:
            chapter_block(22, [
              "Notas.",
              "1.-Primeira regra.",
              "2.-Segunda regra.",
              "3.-Terceira regra."
            ])
        )

      assert Enum.map(notes, & &1.number) == ["1", "2", "3"]

      assert Enum.map(notes, & &1.text) == [
               "1.-Primeira regra.",
               "2.-Segunda regra.",
               "3.-Terceira regra."
             ]
    end

    test "a tabela de uma Nota Complementar faz parte dela" do
      # A NC concede redução "conforme tabela", e a tabela É o conteúdo. Separá-la
      # deixaria a nota sem o que ela promete.
      {:ok, [note]} =
        notes_of(
          chapters: [],
          extra_body:
            paragraph("Capítulo 22") <>
              paragraph("Nota Complementar (NC) da TIPI") <>
              paragraph("NC (22-1) Ficam reduzidas as alíquotas:") <>
              notes_table([{"Produto", "Redução (%)"}, {"Refrigerantes com guaraná", "50"}]) <>
              rate_table([{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"2201", "x", "5"}])
        )

      assert note.kind == :complementary
      assert note.number == "22-1"
      assert note.text =~ "Ficam reduzidas"
      assert note.text =~ "Refrigerantes com guaraná"
      assert note.text =~ "50"
    end
  end

  describe "os quatro tipos" do
    test "distingue nota de capítulo, de subposição e complementar" do
      {:ok, notes} =
        notes_of(
          chapters: [],
          extra_body:
            chapter_block(22, [
              "Notas.",
              "1.-Regra de capítulo.",
              "Nota de subposição.",
              "1.-Regra de subposição.",
              "Nota Complementar (NC) da TIPI",
              "NC (22-1) Regra complementar."
            ])
        )

      assert Enum.map(notes, & &1.kind) == [:chapter, :subheading, :complementary]
    end

    test "`Notas.` antes de qualquer capítulo é nota de seção" do
      # É o que separa as duas no documento: o mesmo cabeçalho significa seção
      # quando ainda não há capítulo corrente, e capítulo quando há.
      {:ok, notes} =
        notes_of(
          chapters: [],
          extra_body:
            paragraph("Seção IV") <>
              paragraph("PRODUTOS DAS INDÚSTRIAS ALIMENTARES") <>
              paragraph("Notas.") <>
              paragraph("1.-Regra de seção.") <>
              chapter_block(22, ["Notas.", "1.-Regra de capítulo."])
        )

      assert [section_note, chapter_note] = notes

      assert section_note.kind == :section
      assert section_note.section == "IV"
      assert section_note.chapter == nil

      assert chapter_note.kind == :chapter
      assert chapter_note.chapter == 22
      assert chapter_note.section == "IV"
    end

    test "aceita as variações de redação do cabeçalho" do
      # O documento varia singular, plural e forma: `Notas.`, `Nota.`,
      # `Notas de subposições.`, `Notas Complementares (NC) da TIPI`.
      for {heading, expected} <- [
            {"Notas.", :chapter},
            {"Nota.", :chapter},
            {"Nota de subposição.", :subheading},
            {"Notas de subposições.", :subheading},
            {"Nota Complementar (NC) da TIPI", :complementary},
            {"Notas Complementares (NC) da TIPI", :complementary},
            {"Nota Complementar.", :complementary}
          ] do
        {:ok, [note]} =
          notes_of(chapters: [], extra_body: chapter_block(22, [heading, "1.-Uma regra."]))

        assert note.kind == expected, "#{heading} deveria dar #{expected}, deu #{note.kind}"
      end
    end
  end

  describe "o capítulo vem do dado, não do marcador" do
    test "notas herdam o capítulo da tabela de alíquotas que as sucede" do
      # O documento publicado **não traz o parágrafo `Capítulo 87`**. Confiar no
      # marcador atribuiria as notas do 87 ao capítulo anterior.
      {:ok, notes} =
        notes_of(
          chapters: [],
          # sem o parágrafo "Capítulo 87", como no arquivo real
          extra_body:
            chapter_block(86, ["Notas.", "1.-Regra do ferroviário."]) <>
              paragraph("Veículos automóveis, tratores, ciclos") <>
              paragraph("Notas.") <>
              paragraph("1.-Regra dos veículos.") <>
              rate_table([{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"87.01", "Tratores", "5"}])
        )

      assert Enum.map(notes, & &1.chapter) == [86, 87]
      assert Enum.at(notes, 1).text =~ "veículos"
    end

    test "nota de seção não ganha capítulo da tabela seguinte" do
      {:ok, notes} =
        notes_of(
          chapters: [],
          extra_body:
            paragraph("Seção IV") <>
              paragraph("Notas.") <>
              paragraph("1.-Regra de seção.") <>
              chapter_block(22, [])
        )

      assert [%{kind: :section, chapter: nil}] = notes
    end
  end

  describe "o que não é nota" do
    test "item numerado fora de um bloco de notas é descartado" do
      # As anotações de alteração — "NC (87-4) até NC (87-12) revogadas pelo
      # Dec. 12.549" — casam com o padrão de numeração mas não estão sob
      # cabeçalho nenhum. São os cabeçalhos que delimitam o que é nota.
      {:ok, notes} =
        notes_of(
          chapters: [],
          extra_body:
            paragraph("Capítulo 87") <>
              paragraph(
                "NC (87-4) até NC (87-12) revogadas pelo Dec. 12.549, de 10 de julho de 2025"
              ) <>
              rate_table([{"NCM", "DESCRIÇÃO", "ALÍQUOTA (%)"}, {"87.01", "x", "5"}])
        )

      assert notes == []
    end

    test "o sumário no começo do documento é ignorado" do
      # Ele repete títulos de seção e capítulo antes do corpo, e chega a listar
      # "Notas de Seção." como item — mas sem o texto das notas.
      {:ok, notes} =
        notes_of(
          chapters: [],
          extra_body:
            paragraph("SUMÁRIO") <>
              paragraph("SEÇÃO I") <>
              paragraph("Notas de Seção.") <>
              paragraph("1Animais vivos.") <>
              paragraph("Capítulo 1") <>
              chapter_block(22, ["Notas.", "1.-A única nota de verdade."])
        )

      assert [note] = notes
      assert note.text == "1.-A única nota de verdade."
    end
  end

  describe "repetição" do
    test "nota repetida verbatim é guardada uma vez" do
      # O documento repete as NCs revogadas do capítulo 87 com texto idêntico.
      # Repetição idêntica não desfaz a citação como chave.
      repeated = "NC (87-7) revogada pelo art. 7º do Dec. 12.549, de 10 de julho de 2025."

      {:ok, notes} =
        notes_of(
          chapters: [],
          extra_body:
            chapter_block(87, [
              "Nota Complementar (NC) da TIPI",
              repeated,
              "Nota Complementar (NC) da TIPI",
              repeated
            ])
        )

      assert [%{number: "87-7"}] = notes
    end

    test "mesma citação com textos diferentes aborta" do
      # Se duas notas compartilham a citação mas dizem coisas diferentes, a
      # citação não identifica uma nota — e o parser tem de dizer isso em vez de
      # escolher uma.
      assert {:error, {:conflicting_notes, {:chapter, _, 22, "1"}}} =
               notes_of(
                 chapters: [],
                 extra_body:
                   chapter_block(22, [
                     "Notas.",
                     "1.-Uma coisa.",
                     "Notas.",
                     "1.-Outra coisa completamente diferente."
                   ])
               )
    end
  end

  describe "erros" do
    test "bytes que não são docx" do
      assert {:error, {:malformed_docx, _}} = TipiParser.parse_notes("não é zip")
    end

    test "documento sem notas devolve lista vazia" do
      assert {:ok, []} = notes_of(chapters: [], extra_body: chapter_block(22, []))
    end
  end

  describe "contra o arquivo real" do
    @describetag :real_file

    test "extrai as notas do DOCX publicado pela Receita" do
      path =
        System.get_env("TIPI_FILE") ||
          flunk("defina TIPI_FILE com o caminho do tipi.docx baixado da Receita")

      assert {:ok, notes} = TipiParser.parse_notes(File.read!(path))

      assert length(notes) > 400

      # Todos os quatro tipos coexistem.
      assert notes |> Enum.map(& &1.kind) |> Enum.uniq() |> Enum.sort() ==
               [:chapter, :complementary, :section, :subheading]

      # Toda nota se localiza: sem capítulo nem seção ela não serve para citar.
      assert Enum.all?(notes, &(&1.chapter != nil or &1.section != nil))
      assert Enum.all?(notes, &(&1.number != nil))

      # A citação é chave dentro de uma edição — é o que a `unique_index` afirma.
      keys = Enum.map(notes, &{&1.kind, &1.section, &1.chapter, &1.number})
      assert length(Enum.uniq(keys)) == length(keys)

      # E o capítulo 87, cujo marcador não existe no documento, tem notas.
      assert Enum.any?(notes, &(&1.chapter == 87))
    end
  end
end
