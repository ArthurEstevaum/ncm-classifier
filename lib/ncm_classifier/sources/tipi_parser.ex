defmodule NcmClassifier.Sources.TipiParser do
  @moduledoc """
  Extrai as alíquotas de IPI do DOCX da TIPI publicado pela Receita Federal.

  Um `.docx` é um zip com XML dentro, então a leitura é em Elixir puro: `:zip`
  do OTP para abrir e varredura do `word/document.xml`. Nenhuma ferramenta
  externa, nenhum `pdftotext`.

  ## O que o documento tem dentro

  Caracterizado contra o arquivo de novembro de 2026:

    * 124 tabelas, das quais **98 têm três colunas** — `NCM | DESCRIÇÃO | ALÍQUOTA (%)`
    * uma tabela (às vezes duas) por capítulo, precedida de um parágrafo
      `Capítulo NN`; nenhuma tabela aparece antes do primeiro capítulo, então
      percorrer o corpo em ordem rastreando o último capítulo visto é suficiente
    * nenhuma tabela aninhada, o que permite delimitá-las por varredura simples
    * **uma célula em cada seis tem mais de um `<w:t>`** — o Word quebra o texto
      em *runs* a cada mudança de formatação, então o texto de uma célula é a
      concatenação de todos eles. Pegar o primeiro truncaria 16% das células.

  ## As marcas da coluna de alíquota

  São quatro naturezas, e `NT` **não é zero**: zero é incidência com alíquota
  nula; `NT` é produto fora do campo de incidência do IPI. Colapsar os dois num
  `0` apagaria uma distinção normativa.

      "NT"      ->  :not_taxed
      "0"       ->  {:percent, Decimal.new("0")}
      "3,25"    ->  {:percent, Decimal.new("3.25")}    # vírgula decimal
      ""        ->  nil                                 # linha de continuação

  ## Função pura

  Recebe os bytes, devolve linhas. Não faz HTTP, não toca no banco e aborta no
  primeiro item malformado — mesma convenção do `NcmClassifier.Sources.NcmParser`.
  """

  alias NcmClassifier.Nomenclature.NcmCodeNormalizer

  @document "word/document.xml"

  # Parágrafos e tabelas na ordem em que aparecem. As duas travessias do módulo
  # — alíquotas e notas — percorrem esta mesma sequência; o que muda é o que
  # cada uma coleta e o que descarta.
  @block ~r{<w:p[ >].*?</w:p>|<w:tbl>.*?</w:tbl>}s

  @type rate :: {:percent, Decimal.t()} | :not_taxed | nil
  @type row :: %{
          chapter: pos_integer(),
          code: String.t() | nil,
          parent_code: String.t() | nil,
          description: String.t(),
          rate: rate(),
          kind: :code | :continuation
        }

  @doc """
  Lê o DOCX e devolve as linhas dos capítulos pedidos.

  Passar `:all` traz todos. O escopo do projeto é parcial de propósito — dois ou
  três capítulos com IPI variado bastam para a tax engine e para a avaliação.

      parse_rates(bytes, [22, 85])
  """
  @spec parse_rates(binary(), [pos_integer()] | :all) :: {:ok, [row()]} | {:error, term()}
  def parse_rates(docx, chapters \\ :all) when is_binary(docx) do
    with {:ok, xml} <- read_document(docx) do
      xml
      |> body()
      |> walk(chapters)
    end
  end

  @doc """
  A proveniência que o arquivo declara sobre si mesmo — e a limitação dela.

  **O DOCX da TIPI não sabe dizer qual edição ele é.** O cabeçalho cita apenas o
  decreto que *instituiu* a tabela (11.158/2022), e isso é idêntico em toda
  edição publicada. A frase "atualizada até novembro de 2026", que identifica a
  edição, está na página da Receita e **não** no arquivo.

  Isso é uma assimetria real entre fontes: o JSON da NCM se identifica
  ("Vigente em 23/12/2026, Resolução Gecex nº 948/2026"), a TIPI não.

  O que dá para recuperar do conteúdo são os **atos de alteração**, que aparecem
  espalhados como anotações nas linhas que cada um modificou. O conjunto deles é
  uma impressão digital da edição, derivada do arquivo em vez de copiada da
  página — e portanto auditável.

  ## A vigência inferida

  Desse conjunto sai o `valid_from`: a **maior** data entre os atos. Se a edição
  incorpora um ato de 22 de setembro de 2026, ela não existia antes disso.

  É o máximo, não o último da lista. O `Regex.scan/2` devolve na ordem do
  documento, e no arquivo real o último ato citado é de abril de 2025, anotado
  numa linha lá do fim — mais de um ano atrás do mais recente. `List.last/1`
  daria a edição errada.

  Três ressalvas que a resposta da API tem de carregar junto:

    * a data de um ato é a da **assinatura**, não a do início do efeito. Aumento
      de IPI ainda espera a noventena do art. 150, III, "c" da Constituição.
    * logo, `valid_from` é um **limite inferior**: a edição certamente não valia
      antes dele, e pode ter passado a valer um pouco depois. A página da Receita
      diz "atualizada até novembro de 2026" onde a inferência dá setembro.
    * `Ato Declaratório Executivo RFB` não muda alíquota — só atualiza o texto da
      TIPI quando a Gecex mexe na NCM. Quem muda alíquota é Decreto. Para situar
      a edição no tempo os dois contam; para "quando a alíquota mudou" seria o
      máximo só sobre os Decretos.

  Por isso o valor vai para o banco com `valid_from_basis: :inferred` ao lado —
  uma vigência inferida não pode se apresentar como apurada — e com
  `valid_from_act`, a citação do ato de onde a data saiu. Sem ela a vigência
  seria afirmação sem como conferir, que é precisamente o que este projeto
  existe para não fazer.
  """
  @spec parse_header(binary()) :: {:ok, map()} | {:error, term()}
  def parse_header(docx) when is_binary(docx) do
    with {:ok, xml} <- read_document(docx),
         text = xml |> body() |> all_text(),
         {:ok, declared_act} <- establishing_act(text),
         {:ok, acts} <- amending_acts(text),
         {:ok, {valid_from_act, valid_from}} <- latest_act(acts, declared_act) do
      {:ok,
       %{
         declared_act: declared_act,
         amending_acts: Enum.map(acts, fn {citation, _date} -> citation end),
         valid_from: valid_from,
         valid_from_act: valid_from_act,
         valid_from_basis: :inferred
       }}
    end
  end

  defp establishing_act(text) do
    case Regex.run(~r/Aprovada pelo (Decreto n[ºo°][^)]*)/u, text) do
      [_, establishing] -> {:ok, squish(establishing)}
      nil -> {:error, {:malformed_header, :establishing_act, String.slice(text, 0, 200)}}
    end
  end

  @act ~r/(?:Ato Declaratório Executivo RFB|Decreto)\s+n[ºo°]\s*[\d.]+,?\s*de\s+(\d{1,2})\s+de\s+(\w+)\s+de\s+(\d{4})/u

  @months %{
    "janeiro" => 1,
    "fevereiro" => 2,
    "março" => 3,
    "abril" => 4,
    "maio" => 5,
    "junho" => 6,
    "julho" => 7,
    "agosto" => 8,
    "setembro" => 9,
    "outubro" => 10,
    "novembro" => 11,
    "dezembro" => 12
  }

  # Devolve `[{citação, data}]` na ordem do documento, sem repetição. Aborta no
  # primeiro ato cuja data não se resolve, como o resto do parser: uma data
  # ilegível aqui subestimaria o `valid_from` e faria a API responder a partir
  # da edição errada, em silêncio.
  defp amending_acts(text) do
    @act
    |> Regex.scan(text)
    |> Enum.reduce_while({:ok, []}, fn [match, day, month, year], {:ok, acts} ->
      citation = squish(match)

      case act_date(day, month, year) do
        {:ok, date} -> {:cont, {:ok, [{citation, date} | acts]}}
        :error -> {:halt, {:error, {:malformed_header, :act_date, citation}}}
      end
    end)
    |> case do
      {:ok, acts} -> {:ok, acts |> Enum.reverse() |> Enum.uniq_by(fn {c, _} -> c end)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp act_date(day, month, year) do
    with {:ok, month} <- Map.fetch(@months, String.downcase(month)),
         {:ok, date} <- Date.new(String.to_integer(year), month, String.to_integer(day)) do
      {:ok, date}
    else
      _ -> :error
    end
  end

  # O ato instituidor também é citado no corpo, então na prática ele já está na
  # lista e a lista nunca vem vazia. Se vier, a edição não se situa no tempo — e
  # uma carga da TIPI que não se situa no tempo não serve para responder por
  # data. Melhor recusar alto do que carregar um `valid_from` nulo que some
  # silenciosamente de todo `valid_from <= $1`.
  defp latest_act([], declared_act),
    do: {:error, {:malformed_header, :no_act_dates, declared_act}}

  defp latest_act(acts, _declared_act),
    do: {:ok, Enum.max_by(acts, fn {_citation, date} -> date end, Date)}

  defp squish(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()

  @doc """
  Extrai as notas: as regras que determinam a classificação.

  A RGI 1, que está no próprio documento, diz que *"a classificação é determinada
  pelos textos das posições e das **Notas de Seção e de Capítulo**"*. Ou seja, nota
  aqui não é comentário — é o que decide. É o corpus que a recuperação precisa, e
  é o que dá o que citar.

  ## A unidade

  Uma linha é **uma nota inteira**, não um parágrafo. A alínea `a) A água do mar
  (posição 25.01)` sozinha não significa nada; ela só vale junto de `1.-O presente
  Capítulo não compreende:`. Agrupar por nota é também o que faz a citação casar
  com a forma que um profissional usa: "Capítulo 22, Nota 1".

  ## A estrutura no documento

      Seção <romano>
        [Notas.]                     -> :section
        Capítulo NN
          [Notas.]                   -> :chapter
          [Nota de subposição.]      -> :subheading
          [Nota Complementar da TIPI]-> :complementary
          tabela de 3 colunas (as alíquotas, que `parse_rates/2` lê)

  O `kind` **precisa** ser gravado, diferente do `kind` dos lançamentos: ele vem
  do cabeçalho que precedeu a nota e não é recuperável a partir da linha.
  """
  @spec parse_notes(binary()) :: {:ok, [note()]} | {:error, term()}
  def parse_notes(docx) when is_binary(docx) do
    with {:ok, xml} <- read_document(docx) do
      xml
      |> body()
      |> walk_notes()
    end
  end

  @type note :: %{
          section: String.t() | nil,
          chapter: pos_integer() | nil,
          kind: :section | :chapter | :subheading | :complementary,
          number: String.t(),
          text: String.t()
        }

  # O sumário no início do documento não precisa ser descartado: ele não contém
  # cabeçalho de nota (`Notas de Seção.` não casa com `Notas.`) nem numeração de
  # nota (`1Animais vivos.` não casa com `1.-`), então nada abre ali. Descartá-lo
  # por um marcador fixo como `Capítulo 1` seria cravar uma suposição sobre um
  # documento específico em troca de nada.
  @section ~r/^Se[çc][ãa]o\s+([IVXL]+)$/iu
  @chapter ~r/^Cap[ií]tulo\s+(\d+)$/iu
  @note_start ~r/^(?:(\d+)\.-|NC\s*\(([\d\-]+)\))/u
  @separator ~r/^_{3,}$/

  defp walk_notes(body) do
    @block
    |> Regex.scan(body)
    |> Enum.map(fn [block] -> {table?(block), {block, text_of(block)}} end)
    |> Enum.reduce(
      %{section: nil, chapter: nil, kind: nil, number: nil, open: nil, pending: [], notes: []},
      &absorb/2
    )
    |> close()
  end

  defp table?(block), do: String.starts_with?(block, "<w:tbl")

  defp absorb({_table?, {_f, ""}}, state), do: state

  defp absorb({true, {table, text}}, %{open: open} = state) when is_binary(open) do
    # Uma tabela dentro de um bloco de notas pertence à nota aberta — é o caso da
    # Nota Complementar, cuja tabela de reduções é o conteúdo dela. A de
    # alíquotas, porém, encerra o bloco e revela o capítulo.
    if rate_table?(table),
      do: state |> flush() |> settle(table),
      else: %{state | open: open <> "\n" <> text}
  end

  defp absorb({true, {table, _text}}, state) do
    if rate_table?(table), do: settle(state, table), else: state
  end

  defp absorb({false, {_f, text}}, state) do
    cond do
      match = Regex.run(@section, text) ->
        %{flush(state) | section: Enum.at(match, 1), chapter: nil, kind: nil}

      match = Regex.run(@chapter, text) ->
        %{flush(state) | chapter: String.to_integer(Enum.at(match, 1)), kind: nil}

      kind = heading_kind(text) ->
        %{flush(state) | kind: kind}

      Regex.match?(@separator, text) ->
        %{flush(state) | kind: nil}

      Regex.match?(@note_start, text) and state.kind != nil ->
        state = flush(state)
        %{state | number: number_of(Regex.run(@note_start, text)), open: text}

      # Um item numerado fora de qualquer bloco de notas não é nota. É o caso
      # das anotações de alteração — "NC (87-4) até NC (87-12) revogadas pelo
      # Dec. 12.549" — que casam com o padrão de numeração mas não estão sob
      # cabeçalho nenhum. Os cabeçalhos é que delimitam o que é nota.
      Regex.match?(@note_start, text) ->
        flush(state)

      is_binary(state.open) ->
        %{state | open: state.open <> " " <> text}

      true ->
        state
    end
  end

  # O capítulo das notas vem da tabela que as sucede, não do marcador: o
  # documento publicado não traz o parágrafo `Capítulo 87`, e confiar no
  # marcador atribuiria as notas do 87 ao 86. O primeiro código da tabela diz,
  # por definição da nomenclatura, de que capítulo ela é.
  defp settle(state, table) do
    chapter = chapter_from_table(table) || state.chapter

    settled =
      Enum.map(state.pending, fn
        %{kind: :section} = note -> note
        note -> %{note | chapter: chapter}
      end)

    %{state | chapter: chapter, pending: [], notes: settled ++ state.notes}
  end

  defp chapter_from_table(table) do
    ~r{<w:tr[ >].*?</w:tr>}s
    |> Regex.scan(table)
    |> Enum.find_value(fn [tr] ->
      with [cell | _] <- Regex.scan(~r{<w:tc>.*?</w:tc>}s, tr),
           {:ok, code} <- NcmCodeNormalizer.normalize_code(text_of(hd(cell))) do
        chapter_of(code)
      else
        _ -> nil
      end
    end)
  end

  # `Notas.`, `Nota de subposições.`, `Notas Complementares (NC) da TIPI` — o
  # documento varia singular, plural e redação, então o casamento é por prefixo.
  defp heading_kind(text) do
    cond do
      Regex.match?(~r/^Notas?\s+Complementar|^Notas\s+Complementares/iu, text) -> :complementary
      Regex.match?(~r/^Nota\s+Complementar/iu, text) -> :complementary
      Regex.match?(~r/^Notas?\s+de\s+subposi/iu, text) -> :subheading
      Regex.match?(~r/^Notas?\.$/iu, text) -> :note_block
      true -> nil
    end
  end

  defp number_of([_, number]) when number != "", do: number
  defp number_of([_, _, number]), do: number
  defp number_of([_, number, ""]), do: number

  defp flush(%{open: nil} = state), do: state

  defp flush(%{open: open} = state) do
    note = %{
      section: state.section,
      chapter: state.chapter,
      kind: resolve_kind(state.kind, state.chapter),
      number: Map.get(state, :number),
      text: squish(open)
    }

    %{state | open: nil, pending: [note | state.pending]}
  end

  # `Notas.` significa nota de capítulo quando há capítulo corrente, e nota de
  # seção quando ainda não há — é o que distingue as duas no documento.
  defp resolve_kind(:note_block, nil), do: :section
  defp resolve_kind(:note_block, _chapter), do: :chapter
  defp resolve_kind(kind, _chapter), do: kind

  defp close(state) do
    state = flush(state)

    (state.pending ++ state.notes)
    |> Enum.reverse()
    |> dedupe()
  end

  # O documento repete algumas notas verbatim — as NCs revogadas do capítulo 87
  # aparecem duas vezes com texto idêntico. Repetição idêntica não desfaz a
  # citação como chave, então guardar uma é correto e não perde nada.
  #
  # Mas duas notas com a *mesma* citação e textos *diferentes* significariam que
  # a citação não identifica uma nota — e aí o parser tem de dizer isso em vez
  # de escolher uma.
  defp dedupe(notes) do
    notes
    |> Enum.reduce_while({%{}, []}, fn note, {seen, kept} ->
      key = {note.kind, note.section, note.chapter, note.number}

      case Map.fetch(seen, key) do
        :error ->
          {:cont, {Map.put(seen, key, note.text), [note | kept]}}

        {:ok, same} when same == note.text ->
          {:cont, {seen, kept}}

        {:ok, _different} ->
          {:halt, {:error, {:conflicting_notes, key}}}
      end
    end)
    |> case do
      {:error, reason} -> {:error, reason}
      {_seen, kept} -> {:ok, Enum.reverse(kept)}
    end
  end

  ## Leitura do zip

  defp read_document(docx) do
    case :zip.extract(docx, [{:file_list, [~c"#{@document}"]}, :memory]) do
      {:ok, [{_name, xml}]} -> {:ok, xml}
      {:ok, []} -> {:error, {:malformed_docx, :missing_document_xml}}
      {:error, reason} -> {:error, {:malformed_docx, reason}}
    end
  end

  defp body(xml) do
    case :binary.match(xml, "<w:body") do
      {at, _len} -> binary_part(xml, at, byte_size(xml) - at)
      :nomatch -> xml
    end
  end

  ## Varredura do corpo

  defp walk(body, chapters) do
    @block
    |> Regex.scan(body)
    |> Enum.reduce_while({nil, []}, fn [block], {chapter, acc} ->
      cond do
        String.starts_with?(block, "<w:tbl") ->
          collect_table(block, chapter, chapters, acc)

        true ->
          {:cont, {chapter_number(block) || chapter, acc}}
      end
    end)
    |> case do
      {:error, reason} -> {:error, reason}
      {_chapter, rows} -> {:ok, Enum.reverse(rows)}
    end
  end

  defp chapter_number(paragraph) do
    with [_, number] <- Regex.run(~r/^Cap[ií]tulo\s+(\d+)/iu, text_of(paragraph)) do
      String.to_integer(number)
    else
      _ -> nil
    end
  end

  defp collect_table(table, chapter, chapters, acc) do
    if rate_table?(table) and wanted?(chapter, chapters) do
      case collect_rows(table, chapter, acc) do
        {:error, reason} -> {:halt, {:error, reason}}
        rows -> {:cont, {chapter, rows}}
      end
    else
      {:cont, {chapter, acc}}
    end
  end

  # Três colunas é necessário mas não suficiente: há tabelas de critérios
  # técnicos (Programa Mover) com três colunas que não são de alíquota. O
  # discriminador confiável é o conteúdo — a tabela de alíquotas abre com o
  # cabeçalho `NCM`, e largura é apresentação.
  defp rate_table?(table) do
    length(Regex.scan(~r/<w:gridCol/, table)) == 3 and first_cell(table) == "NCM"
  end

  defp first_cell(table) do
    with [row] <- Regex.run(~r{<w:tr[ >].*?</w:tr>}s, table),
         [cell] <- Regex.run(~r{<w:tc>.*?</w:tc>}s, row) do
      text_of(cell)
    else
      _ -> nil
    end
  end

  defp wanted?(_chapter, :all), do: true
  defp wanted?(chapter, chapters), do: chapter in chapters

  defp collect_rows(table, chapter, acc) do
    ~r{<w:tr[ >].*?</w:tr>}s
    |> Regex.scan(table)
    |> Enum.reduce_while(acc, fn [tr], rows ->
      case parse_row(tr, chapter, parent_code(rows)) do
        :skip -> {:cont, rows}
        {:ok, row} -> {:cont, [row | rows]}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp parent_code([%{kind: :code, code: code} | _]), do: code
  defp parent_code([%{parent_code: code} | _]), do: code
  defp parent_code(_), do: nil

  defp parse_row(tr, chapter, parent) do
    case Regex.scan(~r{<w:tc>.*?</w:tc>}s, tr) do
      [[first], [second], [third]] ->
        build_row(text_of(first), text_of(second), text_of(third), chapter, parent)

      cells ->
        # `gridSpan` e `vMerge` fazem uma linha ter menos células do que a
        # tabela tem colunas. São 76 no documento inteiro; se alguma cair num
        # capítulo pedido, é melhor falhar alto do que alinhar coluna errada.
        {:error,
         {:unexpected_row_shape, chapter, length(cells), String.slice(text_of(tr), 0, 60)}}
    end
  end

  # Cabeçalho repetido a cada página da tabela.
  defp build_row("NCM", _description, _rate, _chapter, _parent), do: :skip
  defp build_row("", "", "", _chapter, _parent), do: :skip

  defp build_row(raw_code, description, raw_rate, chapter, parent) do
    with {:ok, kind, code} <- classify(raw_code),
         {:ok, rate} <- parse_rate(raw_rate) do
      {:ok,
       %{
         chapter: chapter_of(code) || chapter,
         code: code,
         parent_code: if(kind == :continuation, do: parent),
         description: description,
         rate: rate,
         kind: kind
       }}
    else
      {:error, reason} -> {:error, {:malformed_row, chapter, raw_code, reason}}
    end
  end

  # O documento publicado **não traz o parágrafo `Capítulo 87`** — são 96
  # marcadores para 97 capítulos. Confiar no marcador atribuiria as linhas do 87
  # ao 86. O código da linha é a verdade: seus dois primeiros dígitos são o
  # capítulo, por definição da nomenclatura.
  defp chapter_of(nil), do: nil

  defp chapter_of(code) when byte_size(code) >= 2 do
    code |> binary_part(0, 2) |> String.to_integer()
  end

  defp chapter_of(_code), do: nil

  defp classify(""), do: {:ok, :continuation, nil}

  defp classify(raw_code) do
    case NcmCodeNormalizer.normalize_code(raw_code) do
      {:ok, code} -> {:ok, :code, code}
      {:error, reason} -> {:error, reason}
    end
  end

  defp parse_rate(""), do: {:ok, nil}
  defp parse_rate("NT"), do: {:ok, :not_taxed}

  defp parse_rate(raw) do
    case raw |> String.replace(",", ".") |> Decimal.parse() do
      {decimal, ""} -> {:ok, {:percent, decimal}}
      _ -> {:error, {:invalid_rate, raw}}
    end
  end

  ## Texto

  # O texto de qualquer fragmento é a concatenação de TODOS os `<w:t>` dentro
  # dele. Uma em cada seis células tem mais de um; pegar só o primeiro
  # truncaria 16% do documento.
  @text ~r{<w:t(?:\s[^>]*)?>(.*?)</w:t>}s

  defp text_of(fragment) do
    @text
    |> Regex.scan(fragment)
    |> Enum.map_join(fn [_, t] -> t end)
    |> unescape()
    |> String.trim()
  end

  defp all_text(xml), do: text_of(xml)

  defp unescape(text) do
    text
    |> String.replace("&amp;", "&")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&apos;", "'")
  end
end
