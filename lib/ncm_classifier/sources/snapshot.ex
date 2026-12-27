defmodule NcmClassifier.Sources.Snapshot do
  @moduledoc """
  Tudo que se sabe sobre uma edição de uma fonte recém-baixada, antes de ela
  virar uma `NcmClassifier.Sources.DataLoad`.

  É só dado: os campos de proveniência que abrem a carga (`source`,
  `source_url`, `downloaded_at`, `checksum`, `byte_size`) mais o que o próprio
  arquivo declara (`declared_act`, `declared_valid_on`) e o `payload` já
  decodificado.

  A forma é a mesma para NCM, TIPI e NESH — o que muda entre elas é quem
  produz a struct, não o que ela carrega.
  """

  @enforce_keys [:source, :source_url, :payload, :byte_size, :checksum, :downloaded_at]
  defstruct [
    :source,
    :payload,
    :source_url,
    :byte_size,
    :checksum,
    :downloaded_at,
    :declared_act,
    :declared_valid_on
  ]

  @type t :: %__MODULE__{
          source: atom(),
          payload: map(),
          source_url: String.t(),
          byte_size: non_neg_integer(),
          checksum: String.t(),
          downloaded_at: DateTime.t(),
          declared_act: String.t() | nil,
          declared_valid_on: Date.t() | nil
        }
end
