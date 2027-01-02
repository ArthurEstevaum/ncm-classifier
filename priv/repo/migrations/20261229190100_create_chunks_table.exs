defmodule NcmClassifier.Repo.Migrations.CreateChunksTable do
  use Ecto.Migration

  @moduledoc """
  O corpus recuperável: uma linha por **unidade citável**.

  ## Por que não é uma janela de tokens

  A descrição de um código NCM não se sustenta sozinha:

      0101      Cavalos, asininos e muares, vivos.
      01012     - Cavalos:
      01012100  -- Reprodutores de raça pura

  Os travessões são a fonte dizendo "dependo do que veio antes". Pior: a
  descrição inteira de **1.673 códigos** é a palavra "Outros" — somando variantes
  passa de 3.200. Indexar a coluna `description` como está produz milhares de
  entradas idênticas; não é perda de qualidade, é um índice que não funciona.

  Por isso `content` é texto **derivado**: o caminho dos ancestrais concatenado,
  montado na indexação. E por isso ele mora aqui, e não numa coluna de
  `ncm_codes` — aquela tabela continua sendo registro fiel do que a fonte
  publicou.

  ## Por que uma tabela só para duas fontes

  Código NCM e nota da TIPI têm forma diferente, mas a recuperação precisa
  ranqueá-los juntos: a nota é o que decide entre dois códigos plausíveis. Uma
  tabela, um índice, um ranqueamento — e `citation` como o campo que a resposta
  devolve.
  """

  def change do
    # Pré-requisito das FKs compostas abaixo: o Postgres exige índice único sobre
    # exatamente as colunas referenciadas. Redundantes (o `id` já é único) e
    # baratos.
    create unique_index(:ncm_codes, [:id, :data_load_id])
    create unique_index(:tipi_notes, [:id, :data_load_id])

    create table(:chunks) do
      add :data_load_id, references(:data_loads, on_delete: :delete_all), null: false

      # Duas FKs anuláveis em vez de um `ref` polimórfico: com uma coluna de
      # texto que muda de significado por linha, o banco não consegue impedir um
      # chunk apontando para nota inexistente.
      #
      # O `with:` faz a FK **composta** — `(ncm_code_id, data_load_id)` —, e é
      # ela que torna irrepresentável o erro central deste projeto: um chunk de
      # uma edição apontando para a linha de outra. Como `MATCH SIMPLE` é o
      # padrão, a constraint é satisfeita de graça quando o id é nulo, que é o
      # caso da fonte que não é esta linha.
      add :ncm_code_id,
          references(:ncm_codes, with: [data_load_id: :data_load_id], on_delete: :delete_all)

      add :tipi_note_id,
          references(:tipi_notes, with: [data_load_id: :data_load_id], on_delete: :delete_all)

      # A citação como um profissional a escreve — "NCM 0101.21.00", "Capítulo
      # 22, Nota 1". É o que a resposta devolve e o que permite conferir a
      # afirmação contra a fonte.
      add :citation, :text, null: false

      # O texto indexado. Para código NCM é o caminho inteiro; para nota, a nota
      # com suas alíneas.
      add :content, :text, null: false

      # Para escopo e filtro. Anulável: nota de seção não tem capítulo.
      add :chapter, :integer

      # Coluna gerada, não preenchida pela aplicação: assim é impossível uma
      # linha existir com `content` e `content_tsv` em desacordo.
      add :content_tsv, :tsvector,
        generated: "ALWAYS AS (to_tsvector('portuguese_unaccent', content)) STORED"

      timestamps(type: :utc_datetime)
    end

    # `kind` não existe de propósito: é derivável de qual FK está preenchida, e
    # dado derivável que pode divergir da derivação é passivo — a mesma decisão
    # de `tipi_entries`, que não guarda `:code | :continuation`.
    #
    # Esta check é o que faz as duas FKs anuláveis funcionarem como união em vez
    # de bagunça: nem zero referentes, nem dois.
    create constraint(:chunks, :chunk_refers_to_exactly_one_row,
             check: "num_nonnulls(ncm_code_id, tipi_note_id) = 1"
           )

    # Chunk vazio é unidade recuperável sem nada dentro: dependendo do
    # ranqueador, não casa com nada ou casa com tudo.
    create constraint(:chunks, :content_is_not_blank, check: "length(btrim(content)) > 0")

    # Indexar a mesma linha duas vezes dobraria o peso dela no ranqueamento — bug
    # de relevância que não levanta erro nenhum.
    create unique_index(:chunks, [:ncm_code_id], where: "ncm_code_id IS NOT NULL")
    create unique_index(:chunks, [:tipi_note_id], where: "tipi_note_id IS NOT NULL")

    # GIN, não GiST: `tsvector` é contenção de lexemas discretos, leitura pesada
    # e escrita uma vez por carga — o caso canônico do índice invertido, e o
    # inverso do que o `EXCLUDE` de `validities` precisava.
    create index(:chunks, [:content_tsv], using: :gin)

    # O Postgres não indexa coluna de chave estrangeira sozinho, e toda busca
    # filtra por carga. O `chapter` junto cobre o escopo de capítulo de graça.
    create index(:chunks, [:data_load_id, :chapter])

    # Sem coluna `embedding` ainda, de propósito. A dimensão depende do modelo e
    # o operador do índice depende da métrica — um índice `vector_cosine_ops`
    # nunca é usado por consulta que ordena por `<->`, e a única pista é um Seq
    # Scan no EXPLAIN. Coluna e índice entram juntos, depois da medição, que é
    # também quando passa a existir recall para comparar.
  end
end
