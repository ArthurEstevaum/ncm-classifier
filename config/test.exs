import Config
config :ncm_classifier, Oban, testing: :manual

# Faz o Req resolver as requisições pelos stubs de `Req.Test` em vez da rede.
# Cada teste registra o seu com `Req.Test.stub(NcmClassifier.Adapters.NcmHttp, fun)`.
config :ncm_classifier, :ncm_req_options, plug: {Req.Test, NcmClassifier.Adapters.NcmHttp}

config :ncm_classifier, :tipi_req_options, plug: {Req.Test, NcmClassifier.Adapters.TipiHttp}

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :ncm_classifier, NcmClassifier.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "ncm_classifier_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :ncm_classifier, NcmClassifierWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "Rzj8chHR4x3FaDTGRLYUhtKK7EtgmOUG2W4/bQh3E+rIttAv343XFzyuL13YCHug",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime
