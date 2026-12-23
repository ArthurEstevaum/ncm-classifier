defmodule NcmClassifierWeb.Router do
  use NcmClassifierWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api", NcmClassifierWeb do
    pipe_through :api
  end
end
