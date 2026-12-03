defmodule ClientWrapper.MixProject do
  use Mix.Project

  # SCAFFOLD: replace <SHA> with a full 40-char smalt commit. Placeholder
  # value at authoring time: 8e9ff16aa3fa409274a232e4a2b623e41771f25f
  def project do
    [
      app: :client_wrapper,
      version: "0.1.0",
      elixir: "~> 1.20",
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger]]

  defp deps do
    [
      {:smalt, git: "https://example.invalid/smalt.git", ref: "<SHA>"}
    ]
  end
end
