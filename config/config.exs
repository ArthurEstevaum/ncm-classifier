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
