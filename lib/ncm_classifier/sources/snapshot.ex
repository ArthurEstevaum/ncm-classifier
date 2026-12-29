defmodule NcmClassifier.Sources.Snapshot do
  @moduledoc """
  Estritamente **o que foi baixado**: os bytes crus de uma edição de uma fonte,
  mais o que se sabe sobre o download em si.

  Note o que **não** está aqui: nada que dependa de entender o formato do
  arquivo. `declared_act` e a vigência declarada são *derivados* do conteúdo, e
  derivar é trabalho do parser de cada fonte — não do transporte.

  Essa fronteira é o que permite uma struct só servir às três fontes. O JSON da
  NCM, o DOCX da TIPI e o PDF da NESH não têm nada em comum como conteúdo; como
  download, têm tudo: uma URL, um instante, um tamanho, um checksum e os bytes.
  """

  @enforce_keys [:source, :source_url, :body, :byte_size, :checksum, :downloaded_at]
  defstruct [
    :source,
    :source_url,
    :body,
    :byte_size,
    :checksum,
    :downloaded_at
  ]

  @type t :: %__MODULE__{
          source: atom(),
          source_url: String.t(),
          body: binary(),
          byte_size: non_neg_integer(),
          checksum: String.t(),
          downloaded_at: DateTime.t()
        }
end
