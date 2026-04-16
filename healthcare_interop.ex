defmodule HealthcareInterop do
  @moduledoc """
  HealthcareInterop — A unified Elixir library for requesting and parsing
  FHIR R4, HL7 v2.x, and X12 EDI healthcare transactions.

  ## Quick Start

      # FHIR: Fetch a patient resource
      {:ok, patient} = HealthcareInterop.FHIR.get_resource("https://fhir.example.com", "Patient", "12345",
        auth: {:bearer, "token"}
      )

      # HL7: Parse a raw HL7 v2 message
      {:ok, msg} = HealthcareInterop.HL7.parse(raw_hl7_string)

      # X12: Parse an 837 claim transaction
      {:ok, txn} = HealthcareInterop.X12.parse(raw_x12_string)

  ## Modules

  - `HealthcareInterop.FHIR`    — FHIR R4 REST client + resource parser
  - `HealthcareInterop.HL7`     — HL7 v2.x message parser (ADT, ORU, ORM, etc.)
  - `HealthcareInterop.X12`     — X12 EDI parser (837, 835, 270/271, 276/277, 834)
  - `HealthcareInterop.Client`  — Shared HTTP client (Req-based)
  - `HealthcareInterop.Auth`    — Auth helpers (Bearer, Basic, OAuth2 client-credentials)
  """

  @version "1.0.0"
  def version, do: @version
end
