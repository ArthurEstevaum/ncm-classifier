# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :ncm_classifier, Oban,
  engine: Oban.Engines.Basic,
  notifier: Oban.Notifiers.Postgres,
  queues: [default: 10, ingestion: 1],
  lifeline: [rescue_after: {2, :hours}],
  pruner: [max_age: {1, :day}],
  # Horários em UTC — o cron do Oban sem o pacote `tz` só conhece `Etc/UTC`.
  # 03:00 UTC é meia-noite em Brasília, fora do horário de expediente do gov.br.
  #
  # Diário, e não de hora em hora: a Gecex publica resolução a cada poucas
  # semanas e a TIPI muda algumas vezes por ano. Baixar 4,7 MB do gov.br 24 vezes
  # ao dia para o checksum dizer "igual" é falta de educação, não zelo.
  #
  # As duas fontes ficam 20 minutos apartadas. A fila tem limite 1 e serializaria
  # de todo jeito, mas assim as duas requisições não saem juntas.
  #
  # A varredura de indexação às 04:00 é **rede de segurança**, não o caminho
  # normal: o normal é a ingestão enfileirar a indexação ao concluir. Ela existe
  # para o dia em que esse elo se perder, porque a consequência de perdê-lo é a
  # busca responder pela edição anterior sem nada denunciar.
  cron: [
    crontab: [
      {"0 3 * * *", NcmClassifier.Sources.IngestionWorker, args: %{"source" => "ncm"}},
      {"20 3 * * *", NcmClassifier.Sources.IngestionWorker, args: %{"source" => "tipi"}},
      {"0 4 * * *", NcmClassifier.Retrieval.IndexationWorker}
    ]
  ],
  repo: NcmClassifier.Repo

config :ncm_classifier,
  ecto_repos: [NcmClassifier.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configures the endpoint
config :ncm_classifier, NcmClassifierWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: NcmClassifierWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: NcmClassifier.PubSub,
  live_view: [signing_salt: "VBaj7Aex"]

# Configures Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
