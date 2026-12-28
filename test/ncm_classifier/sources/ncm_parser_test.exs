defmodule NcmClassifier.Sources.NcmParserTest do
  @moduledoc """
  O parser é função pura: sem banco ou HTTP.

  É também o único lugar do projeto que conhece o formato da fonte, então é
  aqui que as três traduções precisam estar amarradas — o código pontuado, a
  data em `DD/MM/YYYY` e o sentinela `31/12/9999`.
  """

  use ExUnit.Case, async: true

  import NcmClassifier.SourcesFixtures

  alias NcmClassifier.Sources.NcmParser

  @data_load_id 42
  @now ~U[2026-12-23 10:00:00Z]

  defp parse(items) do
    items
    |> ncm_payload()
    |> NcmParser.parse_rows(@data_load_id, @now)
  end

  defp parse_one(overrides) do
    case parse([ncm_item(overrides)]) do
      {:ok, [row]} -> {:ok, row}
      other -> other
    end
  end

  describe "parse_header/1" do
    test "extrai o ato e a vigência declarada" do
      assert {:ok, header} = NcmParser.parse_header(ncm_payload())

      assert header == %{
               declared_act: "Resolução Gecex nº 948/2026",
               declared_valid_on: ~D[2026-12-23]
             }
    end

    test "acha a data independente da redação ao redor dela" do
      # A regex existe para isto: o texto em volta é redação da Receita e pode
      # mudar sem aviso; a data não.
      for prose <- [
            "Vigente em 23/12/2026",
            "Tabela vigente em 23/12/2026",
            "23/12/2026",
            "Atualizada até 23/12/2026 conforme ato vigente"
          ] do
        payload = ncm_payload([], %{"Data_Ultima_Atualizacao_NCM" => prose})

        assert {:ok, %{declared_valid_on: ~D[2026-12-23]}} = NcmParser.parse_header(payload),
               "não extraiu a data de #{inspect(prose)}"
      end
    end

    test "recusa cabeçalho sem as chaves, dizendo o que veio no lugar" do
      assert {:error, {:malformed_header, :missing_keys, keys}} =
               NcmParser.parse_header(%{"Outra_Coisa" => 1})

      assert keys == ["Outra_Coisa"]
    end

    test "recusa cabeçalho que não é mapa" do
      assert {:error, {:malformed_header, :not_a_map, []}} = NcmParser.parse_header([])
    end

    test "recusa data ilegível" do
      payload = ncm_payload([], %{"Data_Ultima_Atualizacao_NCM" => "sem data aqui"})

      assert {:error, {:malformed_header, :declared_valid_on, "sem data aqui"}} =
               NcmParser.parse_header(payload)
    end

    test "um ato não-string cai como chave ausente, porque a guarda não casa" do
      assert {:error, {:malformed_header, :missing_keys, _}} =
               NcmParser.parse_header(ncm_payload([], %{"Ato" => nil}))
    end
  end

  describe "parse_rows/3 — a linha produzida" do
    test "sai completa e pronta para insert_all" do
      assert {:ok, row} = parse_one(%{})

      assert row == %{
               data_load_id: @data_load_id,
               code: "01012100",
               description: "-- Reprodutores de raça pura",
               valid_period: %Postgrex.Range{
                 lower: ~D[2022-04-01],
                 upper: :unbound,
                 lower_inclusive: true,
                 upper_inclusive: false
               },
               act_type: "Res Gecex",
               act_number: 272,
               act_year: 2021,
               payload: ncm_item(),
               inserted_at: @now,
               updated_at: @now
             }
    end

    test "converte número e ano do ato de string para inteiro" do
      # A fonte manda string e o schema declara inteiro. Como `insert_all` dumpa
      # mas não casta, a conversão precisa acontecer aqui.
      assert {:ok, %{act_number: 272, act_year: 2021}} = parse_one(%{})
    end

    test "preserva o item cru, com os pontos, no payload" do
      assert {:ok, row} = parse_one(%{"Codigo" => "0102.29.1"})

      assert row.code == "0102291"
      assert row.payload["Codigo"] == "0102.29.1"
    end

    test "injeta o mesmo instante em inserted_at e updated_at" do
      assert {:ok, %{inserted_at: @now, updated_at: @now}} = parse_one(%{})
    end

    test "preserva a ordem dos itens" do
      items = for code <- ~w(01 0101 010121), do: ncm_item(%{"Codigo" => code})

      assert {:ok, rows} = parse(items)
      assert Enum.map(rows, & &1.code) == ~w(01 0101 010121)
    end
  end

  describe "parse_rows/3 — normalização do código" do
    test "remove os pontos em todos os seis níveis" do
      for {published, stored} <- [
            {"01", "01"},
            {"01.01", "0101"},
            {"0101.2", "01012"},
            {"0102.21", "010221"},
            {"0102.29.1", "0102291"},
            {"0101.21.00", "01012100"}
          ] do
        assert {:ok, %{code: ^stored}} = parse_one(%{"Codigo" => published}),
               "#{published} deveria virar #{stored}"
      end
    end

    test "recusa código com caractere que não é dígito" do
      assert {:error, {:malformed_item, "01.X1", {:invalid_code, "01.X1"}}} =
               parse_one(%{"Codigo" => "01.X1"})
    end

    test "recusa código vazio" do
      assert {:error, {:malformed_item, "", {:invalid_code, ""}}} = parse_one(%{"Codigo" => ""})
    end
  end

  describe "parse_rows/3 — vigência" do
    test "o sentinela 31/12/9999 vira limite superior aberto" do
      assert {:ok, %{valid_period: %Postgrex.Range{upper: :unbound}}} =
               parse_one(%{"Data_Fim" => "31/12/9999"})
    end

    test "uma data de fim real vira limite exclusivo no dia seguinte" do
      # A fonte dá fim inclusivo; o range é armazenado semiaberto. O dia a mais
      # no `upper` é a convenção, não um off-by-one.
      assert {:ok, %{valid_period: period}} =
               parse_one(%{"Data_Inicio" => "01/01/2026", "Data_Fim" => "31/12/2026"})

      assert period == %Postgrex.Range{
               lower: ~D[2026-01-01],
               upper: ~D[2027-01-01],
               lower_inclusive: true,
               upper_inclusive: false
             }
    end

    test "um único dia de vigência é intervalo válido, não vazio" do
      assert {:ok, %{valid_period: period}} =
               parse_one(%{"Data_Inicio" => "05/05/2026", "Data_Fim" => "05/05/2026"})

      assert period.lower == ~D[2026-05-05]
      assert period.upper == ~D[2026-05-06]
    end

    test "recusa fim anterior ao início" do
      assert {:error, {:malformed_item, _, {:invalid_period, _, _}}} =
               parse_one(%{"Data_Inicio" => "01/01/2026", "Data_Fim" => "31/12/2025"})
    end

    test "recusa data inexistente no calendário" do
      assert {:error, {:malformed_item, _, {:invalid_date, :valid_from, "31/02/2022"}}} =
               parse_one(%{"Data_Inicio" => "31/02/2022"})
    end

    test "recusa data fora do formato DD/MM/YYYY" do
      assert {:error, {:malformed_item, _, {:invalid_date, :valid_from, "2022-04-01"}}} =
               parse_one(%{"Data_Inicio" => "2022-04-01"})
    end
  end

  describe "parse_rows/3 — aborta no primeiro item ruim" do
    test "não devolve as linhas boas que vieram antes" do
      items = [
        ncm_item(%{"Codigo" => "01"}),
        ncm_item(%{"Codigo" => "0101", "Numero_Ato_Ini" => "27-A"}),
        ncm_item(%{"Codigo" => "010121"})
      ]

      assert {:error, {:malformed_item, "0101", {:invalid_integer, :act_number, "27-A"}}} =
               parse(items)
    end

    test "o erro carrega o código do item, para a falha dizer onde olhar" do
      assert {:error, {:malformed_item, "0101.21.00", _}} =
               parse_one(%{"Ano_Ato_Ini" => "dois mil e vinte e um"})
    end

    test "item com chaves faltando diz quais vieram" do
      assert {:error, {:malformed_item, :missing_keys, ["Codigo"]}} =
               parse([%{"Codigo" => "01"}])
    end

    test "item que não é mapa" do
      assert {:error, {:malformed_item, :not_a_map, "01"}} = parse(["01"])
    end
  end

  describe "parse_rows/3 — envelope malformado" do
    test "recusa payload sem Nomenclaturas" do
      assert {:error, {:malformed_payload, :missing_nomenclaturas}} =
               NcmParser.parse_rows(%{"Ato" => "x"}, @data_load_id, @now)
    end

    test "recusa Nomenclaturas que não é lista" do
      payload = ncm_payload([], %{"Nomenclaturas" => %{}})

      assert {:error, {:malformed_payload, :missing_nomenclaturas}} =
               NcmParser.parse_rows(payload, @data_load_id, @now)
    end

    test "uma lista vazia é válida e produz nenhuma linha" do
      assert {:ok, []} = parse([])
    end
  end

  describe "contra o arquivo real" do
    @describetag :real_file

    test "parseia os 15 mil registros publicados pela Receita" do
      path =
        System.get_env("NCM_FILE") ||
          flunk("defina NCM_FILE com o caminho do JSON baixado do Classif")

      payload = path |> File.read!() |> Jason.decode!()

      assert {:ok, header} = NcmParser.parse_header(payload)
      assert %Date{} = header.declared_valid_on
      assert is_binary(header.declared_act)

      assert {:ok, rows} = NcmParser.parse_rows(payload, @data_load_id, @now)
      assert length(rows) == length(payload["Nomenclaturas"])

      # Remover os pontos não pode colidir dois códigos distintos num só.
      assert rows |> Enum.map(& &1.code) |> Enum.uniq() |> length() == length(rows)

      # Todo código tem vigência aberta neste arquivo; se isso mudar, é notícia.
      assert Enum.all?(rows, &(&1.valid_period.upper == :unbound))
    end
  end
end
