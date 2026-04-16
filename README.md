# HealthcareInterop
A unified, zero-dependency-optional Elixir library for requesting and parsing
healthcare interoperability transactions

├── FHIR            FHIR R4 REST client + typed resource parsers
├── HL7             HL7 v2.x full message parser + extractors + ACK builder
└── X12             X12 EDI envelope/group/transaction parser
├── 837         Health Care Claim
├── 835         ERA / Payment Advice
├── 270/271     Eligibility Inquiry / Response
├── 276/277     Claim Status Request / Response
└── 834         Benefit Enrollment


## Installation

```elixir
# mix.exs
def deps do
  [
    {:healthcare_interop, "~> 1.0"},
    {:req, "~> 0.4"},          # Recommended HTTP client
    {:jason, "~> 1.4"}         # Recommended JSON parser
  ]
end
```

Both `req` and `jason` are **optional** — the library falls back to `:httpc`
and raw string handling if they are not present.

## HIPAA Considerations

- This library does **not** log PHI by default.
- TLS is enforced by `Req` and `:ssl` for all HTTPS connections.
- For audit logging, wrap `Client.get/post` calls in your application layer.
- Review your BAA obligations before storing parsed data.

## License
see LICENSE
