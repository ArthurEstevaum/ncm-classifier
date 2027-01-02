defmodule NcmClassifier.Repo.Migrations.AddUnaccentAndPortugueseSearchConfiguration do
  use Ecto.Migration

  @moduledoc """
  A configuração de busca em português que dobra acento.

  O `portuguese` que vem com o Postgres **não** dobra: `plainto_tsquery` de
  "aguas minerais" não casa com `to_tsvector` de "Águas minerais". Ninguém digita
  acento numa caixa de busca, então sem isto a recuperação já nasce quebrada.

  ## Por que uma configuração, e não uma função

  O caminho que se acha por aí é embrulhar `unaccent()` numa wrapper marcada
  `IMMUTABLE`. Não dá para usar aqui: `unaccent/1` é `STABLE` — ela depende do
  dicionário instalado — e o Postgres recusa função não-imutável em coluna
  gerada e em expressão de índice. Mentir sobre a volatilidade para contornar
  isso é como o índice fica corrompido quando o dicionário muda.

  `to_tsvector(regconfig, text)` **é** imutável quando a configuração vem como
  constante. Então a transformação mora na configuração, não na chamada — e a
  coluna gerada de `chunks` funciona.

  ## O que ela não resolve

  O stemmer Snowball não trata o plural irregular `-al/-ais`: "minerais" vira
  `miner` e "mineral" fica `mineral`. Quem digita "água mineral", que é a forma
  natural, não acha "Águas minerais" nem com esta configuração.

  É limitação do stemmer, não de acento, e é por isso que a linha de base precisa
  ser **medida** antes de qualquer embedding: ela diz exatamente o que falta
  cobrir, em vez de deixar supor.
  """

  def up do
    execute "CREATE EXTENSION IF NOT EXISTS unaccent"

    execute """
    CREATE TEXT SEARCH CONFIGURATION portuguese_unaccent (COPY = portuguese)
    """

    # Os seis tipos de token que carregam palavra. `asciiword` é a maioria do
    # conteúdo e ficaria de fora se o ALTER cobrisse só `word`.
    #
    # `unaccent` é dicionário *filtrante*: ela não encerra a cadeia, repassa o
    # termo sem acento para o `portuguese_stem` radicalizar.
    execute """
    ALTER TEXT SEARCH CONFIGURATION portuguese_unaccent
      ALTER MAPPING FOR asciiword, asciihword, hword_asciipart, word, hword, hword_part
      WITH unaccent, portuguese_stem
    """
  end

  def down do
    execute "DROP TEXT SEARCH CONFIGURATION IF EXISTS portuguese_unaccent"
    execute "DROP EXTENSION IF EXISTS unaccent"
  end
end
