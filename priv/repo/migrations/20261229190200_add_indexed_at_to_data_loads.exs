defmodule NcmClassifier.Repo.Migrations.AddIndexedAtToDataLoads do
  use Ecto.Migration

  @moduledoc """
  Quando a carga passou a ser **buscável**, que não é quando ela entrou.

  Montar chunk — e mais ainda embutir — é caro e não pode acontecer dentro da
  transação da ingestão, que precisa continuar atômica e rápida. Então é um
  segundo job, e entre um e outro existe um estado novo: carga ingerida e ainda
  não indexada.

  A busca não pode responder por ela. Se responder pela anterior sem dizer, volta
  o problema da edição errada por outra porta — e desta vez sem nem uma data para
  denunciar.

  Daí a terceira data da tabela, e as três contam histórias diferentes:

      downloaded_at   quando o arquivo foi baixado
      completed_at    quando os dados entraram, inteiros
      indexed_at      quando dá para buscar
  """

  def change do
    alter table(:data_loads) do
      add :indexed_at, :utc_datetime
    end

    # Indexar antes de concluir a carga não significa nada: os chunks sairiam de
    # dados que ainda podiam ser revertidos.
    create constraint(:data_loads, :indexed_load_is_complete,
             check: "indexed_at IS NULL OR completed_at IS NOT NULL"
           )

    # A busca resolve "a carga buscável mais recente desta fonte" — mesma forma
    # da resolução de edição, com outra condição.
    create index(:data_loads, [:source, :indexed_at])
  end
end
