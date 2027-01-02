defmodule NcmClassifier.Repo.Migrations.AddTrigramSearchToChunks do
  use Ecto.Migration

  @moduledoc """
  Busca por trigrama, para o buraco que o stemmer deixa.

  A configuração `portuguese_unaccent` resolveu acento, mas não resolve plural
  irregular: Snowball manda `minerais` para `miner` e deixa `mineral` como está,
  então "água mineral" — a forma natural — não acha "Águas minerais". Trigrama
  resolve: `similarity('mineral', 'minerais')` é 0,545, bem acima do limiar.

  ## A coluna dobrada é escrita pela aplicação, não gerada

  `similarity()` sobre o texto inteiro não serve — 291 caracteres contra 12 dá
  semelhança perto de zero. O que serve é `word_similarity`/`<%`, que compara a
  consulta contra as palavras dentro do texto.

  Só que o operador precisa de índice, e o índice precisa da expressão
  **imutável** — e `unaccent()` é `STABLE`. Diferente do `tsvector`, aqui não há
  configuração para carregar a transformação.

  Então a dobra acontece em Elixir, na indexação, e vira coluna comum: nenhuma
  função não-imutável em índice, nenhuma wrapper mentindo sobre a volatilidade, e
  a regra fica testável como função pura.
  """

  def up do
    execute "CREATE EXTENSION IF NOT EXISTS pg_trgm"

    alter table(:chunks) do
      add :content_folded, :text
    end

    # GIN e não GiST: trigrama é contenção de tokens discretos, e a tabela é
    # escrita uma vez por carga. Mesma razão do índice de `tsvector`.
    #
    # Vai por `execute` porque a classe de operadores não é expressável pelo
    # `index/3` do Ecto — o `options:` dele vira `WITH (...)`, que é parâmetro de
    # armazenamento, não opclass.
    execute """
    CREATE INDEX chunks_content_folded_trgm_index
      ON chunks USING gin (content_folded gin_trgm_ops)
    """
  end

  def down do
    execute "DROP INDEX IF EXISTS chunks_content_folded_trgm_index"

    alter table(:chunks) do
      remove :content_folded
    end

    execute "DROP EXTENSION IF EXISTS pg_trgm"
  end
end
