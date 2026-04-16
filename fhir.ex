defmodule HealthcareInterop.FHIR do
  @moduledoc """
  FHIR R4 REST client and resource parser.

  Supports:
  - All standard CRUD operations (read, vread, update, patch, delete, create)
  - Search with FHIR query parameters
  - Bundle traversal (searchset, transaction, batch, history)
  - CapabilityStatement / metadata fetch
  - $operations (e.g., $everything, $validate, $match)
  - Structured parsing of common resource types

  ## Usage

      base = "https://hapi.fhir.org/baseR4"
      auth = {:bearer, "my_token"}

      # Read a single resource
      {:ok, patient} = HealthcareInterop.FHIR.get_resource(base, "Patient", "592368", auth: auth)

      # Search
      {:ok, bundle} = HealthcareInterop.FHIR.search(base, "Observation",
        [patient: "592368", code: "8867-4"],
        auth: auth
      )

      # POST a new resource
      {:ok, created} = HealthcareInterop.FHIR.create_resource(base, "Patient", patient_map, auth: auth)

      # Execute a named operation
      {:ok, result} = HealthcareInterop.FHIR.operation(base, "Patient", "592368", "everything", auth: auth)
  """

  alias HealthcareInterop.Client

  @fhir_json "application/fhir+json"
  @fhir_xml "application/fhir+xml"

  # ---------------------------------------------------------------------------
  # CRUD Operations
  # ---------------------------------------------------------------------------

  @doc """
  Read a FHIR resource by type and ID.

  Returns `{:ok, resource_map}` or `{:error, reason}`.
  """
  @spec get_resource(String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def get_resource(base_url, resource_type, id, opts \\ []) do
    client = build_client(base_url, opts)
    path = "/#{resource_type}/#{id}"

    headers = fhir_headers(opts)

    case Client.get(client, path, headers: headers) do
      {:ok, %{status: 200, body: body}} -> parse_body(body)
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, %{status: 410}} -> {:error, :deleted}
      {:ok, %{status: status, body: body}} -> {:error, {:fhir_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Read a specific version of a FHIR resource (vread).
  """
  @spec get_resource_version(String.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def get_resource_version(base_url, resource_type, id, version_id, opts \\ []) do
    client = build_client(base_url, opts)
    path = "/#{resource_type}/#{id}/_history/#{version_id}"

    case Client.get(client, path, headers: fhir_headers(opts)) do
      {:ok, %{status: 200, body: body}} -> parse_body(body)
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, %{status: status, body: body}} -> {:error, {:fhir_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Search for FHIR resources.

  Returns `{:ok, bundle}` where bundle is a parsed FHIR Bundle resource.

  ## Examples

      # Search patients by name
      {:ok, bundle} = FHIR.search(base, "Patient", [family: "Smith", given: "John"])

      # Search observations by patient and LOINC code
      {:ok, bundle} = FHIR.search(base, "Observation",
        [patient: "12345", code: "8867-4", _count: 50]
      )
  """
  @spec search(String.t(), String.t(), keyword() | map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def search(base_url, resource_type, params \\ [], opts \\ []) do
    client = build_client(base_url, opts)
    path = "/#{resource_type}"

    query = normalize_params(params)

    case Client.get(client, path, headers: fhir_headers(opts), query: query) do
      {:ok, %{status: 200, body: body}} ->
        with {:ok, bundle} <- parse_body(body) do
          {:ok, parse_bundle(bundle)}
        end

      {:ok, %{status: status, body: body}} ->
        {:error, {:fhir_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Create a new FHIR resource (POST).
  """
  @spec create_resource(String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def create_resource(base_url, resource_type, resource, opts \\ []) do
    client = build_client(base_url, opts)
    path = "/#{resource_type}"
    body = encode_body(resource, opts)
    headers = [{"Content-Type", @fhir_json}] ++ fhir_headers(opts)

    case Client.post(client, path, body: body, headers: headers) do
      {:ok, %{status: status, body: resp_body}} when status in [200, 201] ->
        parse_body(resp_body)

      {:ok, %{status: status, body: body}} ->
        {:error, {:fhir_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Update a FHIR resource (PUT).
  """
  @spec update_resource(String.t(), String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def update_resource(base_url, resource_type, id, resource, opts \\ []) do
    client = build_client(base_url, opts)
    path = "/#{resource_type}/#{id}"
    body = encode_body(resource, opts)
    headers = [{"Content-Type", @fhir_json}] ++ fhir_headers(opts)

    case Client.put(client, path, body: body, headers: headers) do
      {:ok, %{status: status, body: resp_body}} when status in [200, 201] ->
        parse_body(resp_body)

      {:ok, %{status: status, body: body}} ->
        {:error, {:fhir_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Delete a FHIR resource.
  """
  @spec delete_resource(String.t(), String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def delete_resource(base_url, resource_type, id, opts \\ []) do
    client = build_client(base_url, opts)
    path = "/#{resource_type}/#{id}"

    case Client.delete(client, path, headers: fhir_headers(opts)) do
      {:ok, %{status: status}} when status in [200, 204] -> :ok
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, %{status: status, body: body}} -> {:error, {:fhir_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Execute a FHIR named operation ($operation).

  Examples: $everything, $validate, $match, $translate, $lookup
  """
  @spec operation(String.t(), String.t(), String.t() | nil, String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def operation(base_url, resource_type, id \\ nil, op_name, opts \\ []) do
    client = build_client(base_url, opts)

    path =
      if id do
        "/#{resource_type}/#{id}/$#{op_name}"
      else
        "/#{resource_type}/$#{op_name}"
      end

    params = Keyword.get(opts, :params, [])
    method = Keyword.get(opts, :method, :get)

    result =
      if method == :get do
        Client.get(client, path, headers: fhir_headers(opts), query: params)
      else
        body = Keyword.get(opts, :body, %{})
        Client.post(client, path,
          body: encode_body(body, opts),
          headers: [{"Content-Type", @fhir_json}] ++ fhir_headers(opts)
        )
      end

    case result do
      {:ok, %{status: 200, body: body}} -> parse_body(body)
      {:ok, %{status: status, body: body}} -> {:error, {:fhir_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Fetch the server's CapabilityStatement (metadata).
  """
  @spec capability_statement(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def capability_statement(base_url, opts \\ []) do
    client = build_client(base_url, opts)

    case Client.get(client, "/metadata", headers: fhir_headers(opts)) do
      {:ok, %{status: 200, body: body}} -> parse_body(body)
      {:ok, %{status: status, body: body}} -> {:error, {:fhir_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Post a transaction or batch Bundle to the server.
  """
  @spec transaction(String.t(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  def transaction(base_url, bundle, opts \\ []) do
    client = build_client(base_url, opts)
    body = encode_body(bundle, opts)
    headers = [{"Content-Type", @fhir_json}] ++ fhir_headers(opts)

    case Client.post(client, "/", body: body, headers: headers) do
      {:ok, %{status: 200, body: resp_body}} -> parse_body(resp_body)
      {:ok, %{status: status, body: body}} -> {:error, {:fhir_error, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Follow pagination through a Bundle's `next` link.
  Returns a stream of entries across all pages.
  """
  @spec paginate(String.t(), String.t(), keyword() | map(), keyword()) ::
          Enumerable.t()
  def paginate(base_url, resource_type, params \\ [], opts \\ []) do
    Stream.resource(
      fn -> {:start, base_url, resource_type, params, opts} end,
      &fetch_page/1,
      fn _ -> :ok end
    )
  end

  # ---------------------------------------------------------------------------
  # Bundle Parsing
  # ---------------------------------------------------------------------------

  @doc """
  Parse a FHIR Bundle into a structured map with entries extracted.
  """
  @spec parse_bundle(map()) :: map()
  def parse_bundle(%{"resourceType" => "Bundle"} = bundle) do
    entries =
      bundle
      |> Map.get("entry", [])
      |> Enum.map(fn entry ->
        %{
          full_url: Map.get(entry, "fullUrl"),
          resource: Map.get(entry, "resource"),
          search: Map.get(entry, "search"),
          request: Map.get(entry, "request"),
          response: Map.get(entry, "response")
        }
      end)

    links =
      bundle
      |> Map.get("link", [])
      |> Enum.reduce(%{}, fn link, acc ->
        Map.put(acc, Map.get(link, "relation"), Map.get(link, "url"))
      end)

    %{
      resource_type: "Bundle",
      type: Map.get(bundle, "type"),
      total: Map.get(bundle, "total"),
      id: Map.get(bundle, "id"),
      entries: entries,
      resources: Enum.map(entries, & &1.resource) |> Enum.filter(& &1),
      links: links,
      raw: bundle
    }
  end

  def parse_bundle(other), do: other

  # ---------------------------------------------------------------------------
  # Resource Helpers
  # ---------------------------------------------------------------------------

  @doc """
  Extract a specific field path from a FHIR resource using dot notation.

  ## Examples

      HealthcareInterop.FHIR.get_field(patient, "name.0.family")
      HealthcareInterop.FHIR.get_field(obs, "valueQuantity.value")
  """
  @spec get_field(map(), String.t()) :: term()
  def get_field(resource, path) do
    path
    |> String.split(".")
    |> Enum.reduce(resource, fn
      key, acc when is_map(acc) ->
        case Integer.parse(key) do
          {_n, ""} -> acc
          _ -> Map.get(acc, key)
        end

      key, acc when is_list(acc) ->
        case Integer.parse(key) do
          {n, ""} -> Enum.at(acc, n)
          _ -> nil
        end

      _, _ ->
        nil
    end)
  end

  @doc """
  Extract codings from a CodeableConcept element.
  """
  @spec get_codings(map()) :: [map()]
  def get_codings(%{"coding" => codings}) when is_list(codings), do: codings
  def get_codings(_), do: []

  @doc """
  Extract the display text from a CodeableConcept.
  """
  @spec get_display(map()) :: String.t() | nil
  def get_display(%{"text" => text}) when is_binary(text), do: text
  def get_display(%{"coding" => [%{"display" => d} | _]}), do: d
  def get_display(_), do: nil

  @doc """
  Extract a patient's demographics from a Patient resource.
  """
  @spec parse_patient(map()) :: map()
  def parse_patient(%{"resourceType" => "Patient"} = patient) do
    name = hd(Map.get(patient, "name", [%{}]))

    %{
      id: Map.get(patient, "id"),
      mrn: extract_identifier(patient, "MR"),
      family_name: Map.get(name, "family"),
      given_names: Map.get(name, "given", []),
      full_name: format_name(name),
      birth_date: Map.get(patient, "birthDate"),
      gender: Map.get(patient, "gender"),
      phone: extract_telecom(patient, "phone"),
      email: extract_telecom(patient, "email"),
      address: hd(Map.get(patient, "address", [%{}])),
      active: Map.get(patient, "active", true),
      raw: patient
    }
  end

  def parse_patient(other), do: other

  @doc """
  Extract key fields from an Observation resource.
  """
  @spec parse_observation(map()) :: map()
  def parse_observation(%{"resourceType" => "Observation"} = obs) do
    %{
      id: Map.get(obs, "id"),
      status: Map.get(obs, "status"),
      category: obs |> Map.get("category", []) |> Enum.map(&get_display/1),
      code: get_display(Map.get(obs, "code", %{})),
      code_system: obs |> get_field("code.coding.0.system"),
      code_value: obs |> get_field("code.coding.0.code"),
      value: extract_observation_value(obs),
      unit: obs |> get_field("valueQuantity.unit"),
      reference_range: Map.get(obs, "referenceRange", []),
      effective_date: Map.get(obs, "effectiveDateTime") || Map.get(obs, "effectivePeriod"),
      subject_ref: obs |> get_field("subject.reference"),
      encounter_ref: obs |> get_field("encounter.reference"),
      raw: obs
    }
  end

  def parse_observation(other), do: other

  @doc """
  Extract key fields from a MedicationRequest resource.
  """
  @spec parse_medication_request(map()) :: map()
  def parse_medication_request(%{"resourceType" => "MedicationRequest"} = rx) do
    %{
      id: Map.get(rx, "id"),
      status: Map.get(rx, "status"),
      intent: Map.get(rx, "intent"),
      medication: get_display(Map.get(rx, "medicationCodeableConcept", %{})),
      rxnorm_code: rx |> get_field("medicationCodeableConcept.coding.0.code"),
      subject_ref: rx |> get_field("subject.reference"),
      authored_on: Map.get(rx, "authoredOn"),
      requester_ref: rx |> get_field("requester.reference"),
      dosage: Map.get(rx, "dosageInstruction", []),
      raw: rx
    }
  end

  def parse_medication_request(other), do: other

  @doc """
  Extract key fields from a Condition resource.
  """
  @spec parse_condition(map()) :: map()
  def parse_condition(%{"resourceType" => "Condition"} = condition) do
    %{
      id: Map.get(condition, "id"),
      clinical_status: condition |> get_field("clinicalStatus.coding.0.code"),
      verification_status: condition |> get_field("verificationStatus.coding.0.code"),
      category: condition |> Map.get("category", []) |> Enum.map(&get_display/1),
      code: get_display(Map.get(condition, "code", %{})),
      icd10_code: extract_coding_by_system(condition, "code", "http://hl7.org/fhir/sid/icd-10-cm"),
      snomed_code: extract_coding_by_system(condition, "code", "http://snomed.info/sct"),
      subject_ref: condition |> get_field("subject.reference"),
      onset: Map.get(condition, "onsetDateTime") || Map.get(condition, "onsetPeriod"),
      recorded_date: Map.get(condition, "recordedDate"),
      raw: condition
    }
  end

  def parse_condition(other), do: other

  @doc """
  Extract key fields from a DiagnosticReport resource.
  """
  @spec parse_diagnostic_report(map()) :: map()
  def parse_diagnostic_report(%{"resourceType" => "DiagnosticReport"} = report) do
    %{
      id: Map.get(report, "id"),
      status: Map.get(report, "status"),
      category: report |> Map.get("category", []) |> Enum.map(&get_display/1),
      code: get_display(Map.get(report, "code", %{})),
      subject_ref: report |> get_field("subject.reference"),
      effective_date: Map.get(report, "effectiveDateTime"),
      issued: Map.get(report, "issued"),
      conclusion: Map.get(report, "conclusion"),
      result_refs: report |> Map.get("result", []) |> Enum.map(& &1["reference"]),
      raw: report
    }
  end

  def parse_diagnostic_report(other), do: other

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp build_client(base_url, opts) do
    auth = Keyword.get(opts, :auth)
    timeout = Keyword.get(opts, :timeout, 30_000)
    retries = Keyword.get(opts, :retries, 2)

    Client.new(
      base_url: base_url,
      auth: auth,
      timeout: timeout,
      retries: retries
    )
  end

  defp fhir_headers(opts) do
    accept =
      case Keyword.get(opts, :format, :json) do
        :xml -> @fhir_xml
        _ -> @fhir_json
      end

    [{"Accept", accept}]
  end

  defp normalize_params(params) when is_map(params), do: Map.to_list(params)
  defp normalize_params(params), do: params

  defp parse_body(body) when is_map(body), do: {:ok, body}

  defp parse_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} -> {:ok, map}
      {:error, _} -> {:ok, body}
    end
  rescue
    _ -> {:ok, body}
  end

  defp parse_body(body), do: {:ok, body}

  defp encode_body(body, _opts) when is_binary(body), do: body

  defp encode_body(body, _opts) when is_map(body) do
    case Jason.encode(body) do
      {:ok, json} -> json
      _ -> ""
    end
  rescue
    _ -> ""
  end

  defp extract_identifier(%{"identifier" => identifiers}, type_code) when is_list(identifiers) do
    Enum.find_value(identifiers, fn id ->
      system = get_in(id, ["type", "coding"]) || []
      if Enum.any?(system, &(&1["code"] == type_code)), do: id["value"]
    end)
  end

  defp extract_identifier(_, _), do: nil

  defp extract_telecom(%{"telecom" => telecoms}, system) when is_list(telecoms) do
    Enum.find_value(telecoms, fn t ->
      if t["system"] == system, do: t["value"]
    end)
  end

  defp extract_telecom(_, _), do: nil

  defp format_name(%{"family" => family, "given" => given}) do
    "#{Enum.join(given, " ")} #{family}"
  end

  defp format_name(%{"text" => text}), do: text
  defp format_name(_), do: nil

  defp extract_observation_value(obs) do
    cond do
      v = get_in(obs, ["valueQuantity", "value"]) -> v
      v = get_in(obs, ["valueString"]) -> v
      v = get_in(obs, ["valueBoolean"]) -> v
      v = get_in(obs, ["valueInteger"]) -> v
      v = get_in(obs, ["valueCodeableConcept"]) -> get_display(v)
      v = get_in(obs, ["valueDateTime"]) -> v
      true -> nil
    end
  end

  defp extract_coding_by_system(resource, field_path, system) do
    codings =
      resource
      |> get_field("#{field_path}.coding")

    case codings do
      list when is_list(list) ->
        Enum.find_value(list, fn coding ->
          if coding["system"] == system, do: coding["code"]
        end)

      _ ->
        nil
    end
  end

  defp fetch_page({:start, base_url, resource_type, params, opts}) do
    case search(base_url, resource_type, params, opts) do
      {:ok, bundle} ->
        entries = bundle.resources
        next_url = get_in(bundle.links, ["next"])

        if next_url do
          {entries, {:next, next_url, opts}}
        else
          {entries, :done}
        end

      {:error, _} ->
        {[], :done}
    end
  end

  defp fetch_page({:next, next_url, opts}) do
    client = build_client(nil, opts)

    case Client.get(client, next_url, headers: fhir_headers(opts)) do
      {:ok, %{status: 200, body: body}} ->
        with {:ok, raw} <- parse_body(body) do
          bundle = parse_bundle(raw)
          next_url = get_in(bundle.links, ["next"])
          entries = bundle.resources

          if next_url do
            {entries, {:next, next_url, opts}}
          else
            {entries, :done}
          end
        end

      _ ->
        {[], :done}
    end
  end

  defp fetch_page(:done), do: {:halt, :done}
end
