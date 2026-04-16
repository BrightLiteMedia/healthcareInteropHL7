defmodule HealthcareInterop.MixProject do
  use Mix.Project

  @version "1.0.0"
  @source_url "https://github.com/yourorg/healthcare_interop"

  def project do
    [
      app: :healthcare_interop,
      version: @version,
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      docs: docs(),
      test_coverage: [tool: ExCoveralls],
      dialyzer: [plt_add_apps: [:ex_unit]]
    ]
  end

  def application do
    [
      extra_applications: [:logger, :inets, :ssl]
    ]
  end

  defp deps do
    [
      # HTTP client (optional but recommended)
      {:req, "~> 0.4", optional: true},

      # JSON (optional — falls back to bare string)
      {:jason, "~> 1.4", optional: true},

      # Docs & dev tools
      {:ex_doc, "~> 0.31", only: :dev, runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:excoveralls, "~> 0.18", only: :test},
      {:stream_data, "~> 0.6", only: :test}
    ]
  end

  defp description do
    """
    A unified Elixir library for requesting and parsing FHIR R4, HL7 v2.x,
    and X12 EDI healthcare interoperability transactions.
    """
  end

  defp package do
    [
      name: "healthcare_interop",
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      maintainers: ["Your Name"],
      files: ~w[lib .formatter.exs mix.exs README.md LICENSE CHANGELOG.md]
    ]
  end

  defp docs do
    [
      main: "readme",
      source_url: @source_url,
      source_ref: "v#{@version}",
      extras: ["README.md", "CHANGELOG.md"],
      groups_for_modules: [
        "Core": [HealthcareInterop],
        "FHIR R4": [HealthcareInterop.FHIR],
        "HL7 v2.x": [HealthcareInterop.HL7],
        "X12 EDI": [HealthcareInterop.X12],
        "Infrastructure": [HealthcareInterop.Client]
      ]
    ]
  end
end
