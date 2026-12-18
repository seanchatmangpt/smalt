defmodule ExposureLens.MixProject do
  use Mix.Project

  def project do
    [
      app: :exposure_lens,
      version: "26.12.18",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto]
    ]
  end

  defp deps do
    [
      {:smalt, path: "../.."}
    ]
  end
end
