defmodule NcmClassifier.Repo do
  use Ecto.Repo,
    otp_app: :ncm_classifier,
    adapter: Ecto.Adapters.Postgres
end
