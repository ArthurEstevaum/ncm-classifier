defmodule NcmClassifier.Repo.Migrations.AddValidFromToDataLoads do
  use Ecto.Migration

  # Quando esta edição passou a valer — e **como sabemos disso**.
  #
  # Separado de `declared_valid_on` de propósito. A NCM declara a própria
  # vigência ("Vigente em 23/12/2026"); a TIPI não declara nada, e a data sai do
  # máximo entre as datas dos atos de alteração anotados no corpo do arquivo.
  # Misturar as duas no mesmo campo apagaria exatamente a distinção que o
  # projeto existe para demonstrar: o que a fonte afirmou contra o que nós
  # concluímos.
  #
  # Por isso `valid_from_basis` acompanha a data em vez de ser deduzida da
  # fonte na hora de responder: quem lê a resposta precisa saber se está diante
  # de uma vigência apurada ou inferida, sem consultar uma tabela de regras por
  # fonte que envelhece.
  #
  # Anulável porque a NCM não precisa dela — lá a vigência é por linha, em
  # `ncm_codes.valid_period`, e a carga não tem uma data única. Para a TIPI o
  # parser a exige.
  #
  # Não há `valid_until`: só se sabe que uma edição terminou quando a próxima
  # chega, e gravar isso obrigaria a reescrever a linha anterior a cada carga. O
  # intervalo se deriva na consulta — a edição de uma data é a de maior
  # `valid_from` que não a ultrapassa.
  def change do
    alter table(:data_loads) do
      add :valid_from, :date
      add :valid_from_basis, :string
    end

    create constraint(:data_loads, :valid_from_basis_is_known,
             check: "valid_from_basis IN ('declared', 'inferred')"
           )

    # Uma sem a outra é meia informação: data sem base não diz se dá para
    # confiar nela, base sem data não diz nada.
    create constraint(:data_loads, :valid_from_and_basis_travel_together,
             check: "(valid_from IS NULL) = (valid_from_basis IS NULL)"
           )

    # A resolução de edição por data é `valid_from <= $1 ORDER BY valid_from
    # DESC, downloaded_at DESC LIMIT 1`, por fonte.
    create index(:data_loads, [:source, :valid_from, :downloaded_at])
  end
end
