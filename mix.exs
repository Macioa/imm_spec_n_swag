defmodule ImmSpecNSwag.MixProject do
  use Mix.Project

  def project do
    [
      app: :imm_spec_n_swag,
      version: "0.1.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "Typed OpenAPI specs for Phoenix: @auth declarations, typespec bodies and mix swagger.update"
    ]
  end

  def application, do: [extra_applications: [:logger]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.7"},
      {:plug, "~> 1.14"},
      {:jason, "~> 1.4"},
      {:phoenix_spec, "~> 0.2"},
      {:ecto, "~> 3.10", optional: true}
    ]
  end
end
