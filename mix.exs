defmodule Legion.MixProject do
  use Mix.Project

  def project do
    [
      app: :legion,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [legion: [include_executables_for: [:unix]]]
    ]
  end

  def application do
    [mod: {Legion.Application, []}, extra_applications: [:logger]]
  end

  defp deps do
    [
      {:bandit, "~> 1.5"},
      {:jason, "~> 1.4"},
      {:phoenix, "~> 1.8.0"},
      {:phoenix_live_view, "~> 1.1.0"},
      {:req_llm, "~> 1.32"}
    ]
  end
end
