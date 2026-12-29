defmodule NcmClassifier.Repo.Migrations.AddValidFromActToDataLoads do
  use Ecto.Migration

  # A citação do ato de onde o `valid_from` saiu.
  #
  # Sem ela a vigência é afirmação sem como conferir: "vale desde 2026-09-22" não
  # diz de onde veio a data, e para uma vigência *inferida* isso é o que separa
  # uma conclusão auditável de um palpite com cara de fato.
  #
  # Derivável de `amending_acts` em tese — bastaria reparsear as datas das 20
  # citações e achar a maior —, mas reparsear a própria saída do parser na hora
  # de responder é duplicar a regra num segundo lugar, onde ela deriva calada.
  #
  # Anulável: a NCM declara vigência e não precisa inferir nada.
  def change do
    alter table(:data_loads) do
      add :valid_from_act, :string
    end
  end
end
