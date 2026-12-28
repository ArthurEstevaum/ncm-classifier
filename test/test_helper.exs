# `real_file` depende de um JSON baixado da Receita, informado em NCM_FILE.
# Rode com: NCM_FILE=/tmp/ncm.json mix test --include real_file
ExUnit.start(exclude: [:real_file])
Ecto.Adapters.SQL.Sandbox.mode(NcmClassifier.Repo, :manual)
