defmodule NcmClassifierWeb.Router do
  use NcmClassifierWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api/v1", NcmClassifierWeb do
    pipe_through :api

    get "/ncm/:code", NcmController, :show
  end
end
