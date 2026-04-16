defmodule HealthcareInterop.HL7 do
  @moduledoc """
  HL7 v2.x message parser.

  Supports parsing and inspecting HL7 v2.x messages including:
  - ADT (Admission/Discharge/Transfer): A01–A61
  - ORU (Observation Result): R01
  - ORM/OMG (Order): O01, O19
  - MDM (Medical Document Management): T01–T11
  - SIU (Scheduling): S12–S26
  - MFN (Master File Notification)
  - DFT (Detailed Financial Transaction): P03
  - BAR (Add/Change Billing Account): P01, P02

  ## Format Notes

  Standard HL7 v2 uses `|` as field separator, `^` as component separator,
  `~` as repetition separator, `\\` as escape character, and `&` as subcomponent separator.

  ## Usage

      raw = "MSH|^~\\&|EPIC|HOSPITAL|LAB|LAB|20240101120000||ADT^A01|MSG001|P|2.5|||AL|NE|\\nPID|1||123456^^^MRN||Smith^John^A||19800101|M"

      {:ok, msg} = HealthcareInterop.HL7.parse(raw)

      # Access segments
      pid = HealthcareInterop.HL7.get_segment(msg, "PID")
      patient_name = HealthcareInterop.HL7.get_field(pid, 5)  # PID-5

      # Get component
      last_name = HealthcareInterop.HL7.get_component(patient_name, 1)

      # Convenience extractors
      {:ok, patient} = HealthcareInterop.HL7.extract_patient(msg)
  """

  # Default delimiters per HL7 spec
  @default_segment_sep "\r"
  @default_field_sep "|"
  @default_component_sep "^"
  @default_repeat_sep "~"
  @default_escape "\\"
  @default_subcomp_sep "&"

  defstruct [
    :message_type,
    :event,
    :message_id,
    :sending_app,
    :sending_facility,
    :receiving_app,
    :receiving_facility,
    :timestamp,
    :version,
    :segments,
    :delimiters,
    :raw
  ]

  @type delimiter_set :: %{
          field: String.t(),
          component: String.t(),
          repeat: String.t(),
          escape: String.t(),
          subcomponent: String.t()
        }

  @type segment :: %{
          name: String.t(),
          fields: [term()],
          raw: String.t()
        }

  @type t :: %__MODULE__{
          message_type: String.t() | nil,
          event: String.t() | nil,
          message_id: String.t() | nil,
          sending_app: String.t() | nil,
          sending_facility: String.t() | nil,
          receiving_app: String.t() | nil,
          receiving_facility: String.t() | nil,
          timestamp: String.t() | nil,
          version: String.t() | nil,
          segments: [segment()],
          delimiters: delimiter_set(),
          raw: String.t()
        }

  # ---------------------------------------------------------------------------
  # Parsing
  # ---------------------------------------------------------------------------

  @doc """
  Parse a raw HL7 v2.x message string.

  Handles `\\r`, `\\n`, and `\\r\\n` line endings.
  Returns `{:ok, %HL7{}}` or `{:error, reason}`.
  """
  @spec parse(String.t()) :: {:ok, t()} | {:error, term()}
  def parse(raw) when is_binary(raw) do
    normalized = normalize_newlines(raw)

    with {:ok, delimiters} <- extract_delimiters(normalized),
         segments <- split_segments(normalized, delimiters),
         {:ok, parsed_segments} <- parse_segments(segments, delimiters),
         {:ok, msh} <- get_msh(parsed_segments) do
      msg = %__MODULE__{
        message_type: get_field_value(msh, 9, 1, delimiters),
        event: get_field_value(msh, 9, 2, delimiters),
        message_id: get_field_value(msh, 10, 1, delimiters),
        sending_app: get_field_value(msh, 3, 1, delimiters),
        sending_facility: get_field_value(msh, 4, 1, delimiters),
        receiving_app: get_field_value(msh, 5, 1, delimiters),
        receiving_facility: get_field_value(msh, 6, 1, delimiters),
        timestamp: get_field_value(msh, 7, 1, delimiters),
        version: get_field_value(msh, 12, 1, delimiters),
        segments: parsed_segments,
        delimiters: delimiters,
        raw: raw
      }

      {:ok, msg}
    end
  end

  def parse(_), do: {:error, :invalid_input}

  # ---------------------------------------------------------------------------
  # Segment Access
  # ---------------------------------------------------------------------------

  @doc "Get the first segment with the given name (e.g., \"PID\", \"MSH\")."
  @spec get_segment(t(), String.t()) :: segment() | nil
  def get_segment(%__MODULE__{segments: segs}, name) do
    Enum.find(segs, &(&1.name == name))
  end

  @doc "Get all segments with the given name."
  @spec get_segments(t(), String.t()) :: [segment()]
  def get_segments(%__MODULE__{segments: segs}, name) do
    Enum.filter(segs, &(&1.name == name))
  end

  @doc """
  Get a field value from a segment by field index (1-based, matching HL7 notation).

  For MSH, field 1 is the field separator itself; field 2 is encoding chars.
  Field indices match HL7 spec (MSH-3, PID-5, etc.).
  """
  @spec get_field(segment(), non_neg_integer()) :: term()
  def get_field(%{fields: fields}, index) do
    Enum.at(fields, index - 1)
  end

  @doc """
  Get a component from a field value (1-based).
  """
  @spec get_component(term(), non_neg_integer()) :: String.t() | nil
  def get_component(field, component_index) when is_list(field) do
    field
    |> Enum.at(component_index - 1)
    |> unwrap_component()
  end

  def get_component(field, 1) when is_binary(field), do: field
  def get_component(_, _), do: nil

  @doc """
  Get a repetition from a field value (1-based).
  """
  @spec get_repetition(term(), non_neg_integer()) :: term()
  def get_repetition(field, rep_index) when is_list(field) do
    Enum.at(field, rep_index - 1)
  end

  def get_repetition(field, 1), do: field
  def get_repetition(_, _), do: nil

  # ---------------------------------------------------------------------------
  # Convenience Extractors
  # ---------------------------------------------------------------------------

  @doc """
  Extract patient demographics from PID segment.
  """
  @spec extract_patient(t()) :: {:ok, map()} | {:error, :no_pid}
  def extract_patient(%__MODULE__{} = msg) do
    case get_segment(msg, "PID") do
      nil ->
        {:error, :no_pid}

      pid ->
        name_field = get_field(pid, 5)
        dob = get_field(pid, 7) |> to_string_value()
        gender = get_field(pid, 8) |> to_string_value()
        ssn = get_field(pid, 19) |> to_string_value()

        patient = %{
          patient_id: extract_cx_id(get_field(pid, 3)),
          mrn: extract_mrn(get_field(pid, 3)),
          account_number: extract_cx_id(get_field(pid, 18)),
          last_name: get_component(name_field, 1),
          first_name: get_component(name_field, 2),
          middle_name: get_component(name_field, 3),
          suffix: get_component(name_field, 4),
          prefix: get_component(name_field, 5),
          date_of_birth: parse_hl7_date(dob),
          gender: expand_gender(gender),
          ssn: ssn,
          race: get_field(pid, 10) |> to_string_value(),
          address: extract_address(get_field(pid, 11)),
          phone_home: get_field(pid, 13) |> to_string_value(),
          phone_work: get_field(pid, 14) |> to_string_value(),
          language: get_field(pid, 15) |> to_string_value(),
          marital_status: get_field(pid, 16) |> to_string_value(),
          religion: get_field(pid, 17) |> to_string_value(),
          ethnicity: get_field(pid, 22) |> to_string_value()
        }

        {:ok, patient}
    end
  end

  @doc """
  Extract visit/encounter info from PV1 segment.
  """
  @spec extract_visit(t()) :: {:ok, map()} | {:error, :no_pv1}
  def extract_visit(%__MODULE__{} = msg) do
    case get_segment(msg, "PV1") do
      nil ->
        {:error, :no_pv1}

      pv1 ->
        admit_date = get_field(pv1, 44) |> to_string_value()
        disch_date = get_field(pv1, 45) |> to_string_value()
        attending = get_field(pv1, 7)
        admitting = get_field(pv1, 17)

        visit = %{
          set_id: get_field(pv1, 1) |> to_string_value(),
          patient_class: get_field(pv1, 2) |> to_string_value(),
          patient_location: extract_pl(get_field(pv1, 3)),
          admission_type: get_field(pv1, 4) |> to_string_value(),
          attending_provider: extract_xcn(attending),
          admitting_provider: extract_xcn(admitting),
          visit_number: extract_cx_id(get_field(pv1, 19)),
          admit_datetime: parse_hl7_datetime(admit_date),
          discharge_datetime: parse_hl7_datetime(disch_date),
          discharge_disposition: get_field(pv1, 36) |> to_string_value(),
          admit_source: get_field(pv1, 14) |> to_string_value(),
          financial_class: get_field(pv1, 20) |> to_string_value()
        }

        {:ok, visit}
    end
  end

  @doc """
  Extract all OBX (Observation Result) segments from an ORU message.
  """
  @spec extract_observations(t()) :: [map()]
  def extract_observations(%__MODULE__{} = msg) do
    msg
    |> get_segments("OBX")
    |> Enum.map(&parse_obx/1)
  end

  @doc """
  Extract all OBR (Observation Request) segments.
  """
  @spec extract_orders(t()) :: [map()]
  def extract_orders(%__MODULE__{} = msg) do
    msg
    |> get_segments("OBR")
    |> Enum.map(&parse_obr/1)
  end

  @doc """
  Extract insurance/coverage from IN1 segments.
  """
  @spec extract_insurance(t()) :: [map()]
  def extract_insurance(%__MODULE__{} = msg) do
    msg
    |> get_segments("IN1")
    |> Enum.map(&parse_in1/1)
  end

  @doc """
  Extract diagnosis codes from DG1 segments.
  """
  @spec extract_diagnoses(t()) :: [map()]
  def extract_diagnoses(%__MODULE__{} = msg) do
    msg
    |> get_segments("DG1")
    |> Enum.map(fn dg1 ->
      code_field = get_field(dg1, 3)

      %{
        set_id: get_field(dg1, 1) |> to_string_value(),
        coding_system: get_component(code_field, 3),
        code: get_component(code_field, 1),
        description: get_component(code_field, 2),
        diagnosis_type: get_field(dg1, 6) |> to_string_value(),
        diagnosis_datetime: get_field(dg1, 5) |> to_string_value() |> parse_hl7_datetime()
      }
    end)
  end

  @doc """
  Build a basic ACK (acknowledgement) response for a given message.
  """
  @spec build_ack(t(), String.t()) :: String.t()
  def build_ack(%__MODULE__{} = msg, ack_code \\ "AA") do
    now = format_hl7_datetime(DateTime.utc_now())
    ack_msg_id = "ACK#{System.unique_integer([:positive])}"

    "MSH|^~\\&|#{msg.receiving_app}|#{msg.receiving_facility}|#{msg.sending_app}|#{msg.sending_facility}|#{now}||ACK^#{msg.event}|#{ack_msg_id}|P|#{msg.version}\rMSA|#{ack_code}|#{msg.message_id}"
  end

  # ---------------------------------------------------------------------------
  # Segment Builders
  # ---------------------------------------------------------------------------

  @doc """
  Build a raw HL7 segment string from a name and list of field values.
  """
  @spec build_segment(String.t(), [term()]) :: String.t()
  def build_segment(name, fields) do
    field_str = Enum.map_join(fields, @default_field_sep, &encode_field/1)
    "#{name}|#{field_str}"
  end

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  defp normalize_newlines(raw) do
    raw
    |> String.replace("\r\n", "\r")
    |> String.replace("\n", "\r")
  end

  defp extract_delimiters(<<"MSH", field_sep::binary-size(1), encoding::binary-size(4), _::binary>>) do
    <<comp_sep::binary-size(1), rep_sep::binary-size(1), escape::binary-size(1), subcomp::binary-size(1)>> = encoding

    {:ok,
     %{
       field: field_sep,
       component: comp_sep,
       repeat: rep_sep,
       escape: escape,
       subcomponent: subcomp
     }}
  end

  defp extract_delimiters(_) do
    {:ok,
     %{
       field: @default_field_sep,
       component: @default_component_sep,
       repeat: @default_repeat_sep,
       escape: @default_escape,
       subcomponent: @default_subcomp_sep
     }}
  end

  defp split_segments(raw, _delimiters) do
    raw
    |> String.split("\r")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp parse_segments(segments, delimiters) do
    parsed =
      Enum.map(segments, fn seg ->
        parts = String.split(seg, delimiters.field)
        name = hd(parts)

        fields =
          if name == "MSH" do
            # MSH is special: field 1 is the delimiter itself
            [delimiters.field | Enum.map(tl(parts), &parse_field(&1, delimiters))]
          else
            Enum.map(tl(parts), &parse_field(&1, delimiters))
          end

        %{name: name, fields: fields, raw: seg}
      end)

    {:ok, parsed}
  end

  defp parse_field("", _), do: nil

  defp parse_field(value, delimiters) do
    if String.contains?(value, delimiters.repeat) do
      value
      |> String.split(delimiters.repeat)
      |> Enum.map(&parse_components(&1, delimiters))
    else
      parse_components(value, delimiters)
    end
  end

  defp parse_components("", _), do: nil

  defp parse_components(value, delimiters) do
    if String.contains?(value, delimiters.component) do
      value
      |> String.split(delimiters.component)
      |> Enum.map(&parse_subcomponents(&1, delimiters))
    else
      unescape(value, delimiters)
    end
  end

  defp parse_subcomponents("", _), do: nil

  defp parse_subcomponents(value, delimiters) do
    if String.contains?(value, delimiters.subcomponent) do
      String.split(value, delimiters.subcomponent)
    else
      unescape(value, delimiters)
    end
  end

  defp unescape(value, %{escape: esc}) do
    value
    |> String.replace("#{esc}F#{esc}", "|")
    |> String.replace("#{esc}S#{esc}", "^")
    |> String.replace("#{esc}T#{esc}", "&")
    |> String.replace("#{esc}R#{esc}", "~")
    |> String.replace("#{esc}E#{esc}", esc)
    |> String.replace("#{esc}.br#{esc}", "\n")
  end

  defp get_msh([%{name: "MSH"} = msh | _]), do: {:ok, msh}
  defp get_msh([_ | rest]), do: get_msh(rest)
  defp get_msh([]), do: {:error, :no_msh}

  defp get_field_value(%{fields: fields}, field_idx, comp_idx, _delimiters) do
    field = Enum.at(fields, field_idx - 1)
    get_component(field, comp_idx)
  end

  defp unwrap_component(nil), do: nil
  defp unwrap_component(v) when is_binary(v), do: v
  defp unwrap_component([v | _]) when is_binary(v), do: v
  defp unwrap_component([v | _]), do: unwrap_component(v)
  defp unwrap_component(v), do: to_string(v)

  defp to_string_value(nil), do: nil
  defp to_string_value(v) when is_binary(v), do: v
  defp to_string_value(v) when is_list(v), do: get_component(v, 1)
  defp to_string_value(v), do: to_string(v)

  defp extract_cx_id(nil), do: nil
  defp extract_cx_id(field) when is_list(field), do: get_component(field, 1)
  defp extract_cx_id(field), do: to_string_value(field)

  defp extract_mrn(nil), do: nil

  defp extract_mrn(field) when is_list(field) do
    # CX: id ^ check_digit ^ check_scheme ^ assigning_authority ^ id_type
    # id_type "MR" = Medical Record Number
    id_type = get_component(field, 5)
    id = get_component(field, 1)
    if id_type in ["MR", nil], do: id, else: nil
  end

  defp extract_mrn(field), do: to_string_value(field)

  defp extract_address(nil), do: %{}

  defp extract_address(field) when is_list(field) do
    %{
      street: get_component(field, 1),
      other: get_component(field, 2),
      city: get_component(field, 3),
      state: get_component(field, 4),
      zip: get_component(field, 5),
      country: get_component(field, 6),
      type: get_component(field, 7)
    }
  end

  defp extract_address(field), do: %{street: to_string_value(field)}

  defp extract_pl(nil), do: %{}

  defp extract_pl(field) when is_list(field) do
    %{
      point_of_care: get_component(field, 1),
      room: get_component(field, 2),
      bed: get_component(field, 3),
      facility: get_component(field, 4),
      location_status: get_component(field, 5),
      location_type: get_component(field, 9),
      building: get_component(field, 7),
      floor: get_component(field, 8)
    }
  end

  defp extract_pl(_), do: %{}

  defp extract_xcn(nil), do: nil

  defp extract_xcn(field) when is_list(field) do
    %{
      id: get_component(field, 1),
      last_name: get_component(field, 2),
      first_name: get_component(field, 3),
      middle_name: get_component(field, 4),
      suffix: get_component(field, 5),
      prefix: get_component(field, 6),
      npi: get_component(field, 9)
    }
  end

  defp extract_xcn(_), do: nil

  defp parse_obx(obx) do
    obs_id_field = get_field(obx, 3)

    %{
      set_id: get_field(obx, 1) |> to_string_value(),
      value_type: get_field(obx, 2) |> to_string_value(),
      observation_id: get_component(obs_id_field, 1),
      observation_name: get_component(obs_id_field, 2),
      coding_system: get_component(obs_id_field, 3),
      sub_id: get_field(obx, 4) |> to_string_value(),
      value: get_field(obx, 5) |> to_string_value(),
      units: get_field(obx, 6) |> extract_ce(),
      reference_range: get_field(obx, 7) |> to_string_value(),
      abnormal_flags: get_field(obx, 8) |> to_string_value(),
      result_status: get_field(obx, 11) |> to_string_value(),
      observation_datetime: get_field(obx, 14) |> to_string_value() |> parse_hl7_datetime(),
      producing_entity: get_field(obx, 15) |> extract_ce()
    }
  end

  defp parse_obr(obr) do
    universal_service = get_field(obr, 4)

    %{
      set_id: get_field(obr, 1) |> to_string_value(),
      placer_order_number: get_field(obr, 2) |> to_string_value(),
      filler_order_number: get_field(obr, 3) |> to_string_value(),
      service_id: get_component(universal_service, 1),
      service_name: get_component(universal_service, 2),
      service_coding_system: get_component(universal_service, 3),
      priority: get_field(obr, 5) |> to_string_value(),
      requested_datetime: get_field(obr, 6) |> to_string_value() |> parse_hl7_datetime(),
      observation_datetime: get_field(obr, 7) |> to_string_value() |> parse_hl7_datetime(),
      status: get_field(obr, 25) |> to_string_value(),
      ordering_provider: get_field(obr, 16) |> extract_xcn()
    }
  end

  defp parse_in1(in1) do
    %{
      set_id: get_field(in1, 1) |> to_string_value(),
      plan_id: get_field(in1, 2) |> extract_ce(),
      company_id: get_field(in1, 3) |> extract_cx_id(),
      company_name: get_field(in1, 4) |> to_string_value(),
      group_number: get_field(in1, 8) |> to_string_value(),
      group_name: get_field(in1, 9) |> to_string_value(),
      insured_id: get_field(in1, 36) |> to_string_value(),
      plan_type: get_field(in1, 15) |> to_string_value(),
      insured_name: get_field(in1, 16) |> extract_xcn(),
      insured_dob: get_field(in1, 18) |> to_string_value() |> parse_hl7_date(),
      authorization_number: get_field(in1, 14) |> to_string_value(),
      effective_date: get_field(in1, 12) |> to_string_value() |> parse_hl7_date(),
      expiration_date: get_field(in1, 13) |> to_string_value() |> parse_hl7_date()
    }
  end

  defp extract_ce(nil), do: nil
  defp extract_ce(field) when is_binary(field), do: %{code: field}

  defp extract_ce(field) when is_list(field) do
    %{
      code: get_component(field, 1),
      text: get_component(field, 2),
      coding_system: get_component(field, 3),
      alternate_code: get_component(field, 4),
      alternate_text: get_component(field, 5)
    }
  end

  defp expand_gender("M"), do: "Male"
  defp expand_gender("F"), do: "Female"
  defp expand_gender("O"), do: "Other"
  defp expand_gender("U"), do: "Unknown"
  defp expand_gender("A"), do: "Ambiguous"
  defp expand_gender("N"), do: "Not Applicable"
  defp expand_gender(g), do: g

  defp parse_hl7_date(nil), do: nil
  defp parse_hl7_date(""), do: nil

  defp parse_hl7_date(<<year::binary-4, month::binary-2, day::binary-2, _::binary>>) do
    case Date.new(String.to_integer(year), String.to_integer(month), String.to_integer(day)) do
      {:ok, date} -> date
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp parse_hl7_date(_), do: nil

  defp parse_hl7_datetime(nil), do: nil
  defp parse_hl7_datetime(""), do: nil

  defp parse_hl7_datetime(value) when is_binary(value) and byte_size(value) >= 8 do
    # YYYYMMDDHHmmss[.SSSS][+/-ZZZZ]
    parse_hl7_date(value)
  end

  defp parse_hl7_datetime(_), do: nil

  defp format_hl7_datetime(%DateTime{} = dt) do
    Calendar.strftime(dt, "%Y%m%d%H%M%S")
  end

  defp encode_field(nil), do: ""
  defp encode_field(v) when is_binary(v), do: v
  defp encode_field(v) when is_integer(v), do: Integer.to_string(v)
  defp encode_field(v) when is_float(v), do: Float.to_string(v)
  defp encode_field(v) when is_list(v), do: Enum.map_join(v, "^", &encode_field/1)
  defp encode_field(v), do: to_string(v)
end
