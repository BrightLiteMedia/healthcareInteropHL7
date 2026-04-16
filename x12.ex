defmodule HealthcareInterop.X12 do
  @moduledoc """
  X12 EDI transaction parser for healthcare transactions.

  Supports the following transaction sets:
  - **837P/I/D** — Health Care Claim (Professional, Institutional, Dental)
  - **835**      — Health Care Claim Payment/Advice (ERA)
  - **270/271**  — Eligibility Benefit Inquiry and Response
  - **276/277**  — Health Care Claim Status Request and Response
  - **834**      — Benefit Enrollment and Maintenance

  ## Format

  Standard X12 uses:
  - `~` as segment terminator
  - `*` as element separator
  - `:` as component separator
  - `^` as repetition separator

  These are read from the ISA (interchange control header) segment dynamically.

  ## Usage

      raw = "ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *230101*1200*^*00501*000000001*0*P*:~GS*HC*SENDER*RECEIVER*20230101*1200*1*X*005010X222A1~..."

      {:ok, envelope} = HealthcareInterop.X12.parse(raw)

      # Access transaction sets
      [txn | _] = envelope.transaction_sets
      IO.inspect(txn.transaction_type)   # "837"

      # Use a type-specific extractor
      {:ok, claim} = HealthcareInterop.X12.extract_837(txn)
      {:ok, payment} = HealthcareInterop.X12.extract_835(txn)
      {:ok, eligibility} = HealthcareInterop.X12.extract_271(txn)
  """

  defstruct [
    :isa,
    :iea,
    :functional_groups,
    :transaction_sets,
    :delimiters,
    :raw
  ]

  @type delimiter_set :: %{
          element: String.t(),
          component: String.t(),
          repetition: String.t(),
          segment: String.t()
        }

  @type segment :: %{name: String.t(), elements: [String.t()]}

  @type transaction_set :: %{
          transaction_type: String.t(),
          control_number: String.t(),
          segments: [segment()],
          raw_segments: [String.t()]
        }

  @type t :: %__MODULE__{
          isa: map(),
          iea: map() | nil,
          functional_groups: [map()],
          transaction_sets: [transaction_set()],
          delimiters: delimiter_set(),
          raw: String.t()
        }

  # ---------------------------------------------------------------------------
  # Parsing
  # ---------------------------------------------------------------------------

  @doc """
  Parse a raw X12 EDI string.

  Returns `{:ok, %X12{}}` or `{:error, reason}`.
  """
  @spec parse(String.t()) :: {:ok, t()} | {:error, term()}
  def parse(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    with {:ok, delimiters} <- extract_delimiters(trimmed),
         segments <- split_segments(trimmed, delimiters),
         {:ok, parsed} <- parse_envelope(segments, delimiters) do
      {:ok, %__MODULE__{parsed | raw: raw, delimiters: delimiters}}
    end
  end

  def parse(_), do: {:error, :invalid_input}

  # ---------------------------------------------------------------------------
  # Segment Access
  # ---------------------------------------------------------------------------

  @doc "Get all segments with the given name from a transaction set."
  @spec get_segments(transaction_set(), String.t()) :: [segment()]
  def get_segments(%{segments: segs}, name) do
    Enum.filter(segs, &(&1.name == name))
  end

  @doc "Get the first segment with the given name."
  @spec get_segment(transaction_set(), String.t()) :: segment() | nil
  def get_segment(%{segments: segs}, name) do
    Enum.find(segs, &(&1.name == name))
  end

  @doc "Get element by 1-based index from a segment."
  @spec element(segment(), non_neg_integer()) :: String.t() | nil
  def element(%{elements: elems}, index) do
    Enum.at(elems, index - 1)
  end

  @doc "Get component from element by 1-based index."
  @spec component(String.t() | nil, non_neg_integer(), delimiter_set()) :: String.t() | nil
  def component(nil, _, _), do: nil
  def component(elem, index, %{component: comp_sep}) when is_binary(elem) do
    elem |> String.split(comp_sep) |> Enum.at(index - 1)
  end

  # ---------------------------------------------------------------------------
  # 837 — Health Care Claim
  # ---------------------------------------------------------------------------

  @doc """
  Extract a structured 837 (Health Care Claim) from a parsed transaction set.
  """
  @spec extract_837(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract_837(%{transaction_type: "837"} = txn) do
    bpr_like = get_segment(txn, "BHT")
    nm1_segs = get_segments(txn, "NM1")
    clm_segs = get_segments(txn, "CLM")
    hi_segs = get_segments(txn, "HI")
    sv1_segs = get_segments(txn, "SV1")
    sv2_segs = get_segments(txn, "SV2")
    ref_segs = get_segments(txn, "REF")
    dtp_segs = get_segments(txn, "DTP")
    loop_2010aa = find_nm1_loop(nm1_segs, "85")  # Billing Provider
    loop_2010ab = find_nm1_loop(nm1_segs, "87")  # Pay-to Address
    loop_2010ba = find_nm1_loop(nm1_segs, "IL")  # Subscriber
    loop_2010ca = find_nm1_loop(nm1_segs, "QC")  # Patient

    claim =
      case clm_segs do
        [] -> nil
        [clm | _] ->
          %{
            claim_id: element(clm, 1),
            total_charge: element(clm, 2),
            facility_code: component(element(clm, 5), 1, txn_delimiters(txn)),
            facility_qualifier: component(element(clm, 5), 2, txn_delimiters(txn)),
            claim_frequency: component(element(clm, 5), 3, txn_delimiters(txn)),
            provider_signature: element(clm, 6),
            assignment_of_benefits: element(clm, 7),
            release_of_info: element(clm, 8),
            related_causes_code: element(clm, 11)
          }
      end

    diagnoses =
      hi_segs
      |> Enum.flat_map(fn hi ->
        hi.elements
        |> Enum.reject(&is_nil/1)
        |> Enum.map(fn elem ->
          qual = component(elem, 1, txn_delimiters(txn))
          code = component(elem, 2, txn_delimiters(txn))
          if qual && code, do: %{qualifier: qual, code: code, present_on_admission: component(elem, 9, txn_delimiters(txn))}, else: nil
        end)
        |> Enum.reject(&is_nil/1)
      end)

    service_lines =
      sv1_segs
      |> Enum.with_index(1)
      |> Enum.map(fn {sv1, idx} ->
        proc = element(sv1, 1)
        %{
          line: idx,
          procedure_code: component(proc, 2, txn_delimiters(txn)),
          modifier_1: component(proc, 3, txn_delimiters(txn)),
          modifier_2: component(proc, 4, txn_delimiters(txn)),
          revenue_code: component(proc, 1, txn_delimiters(txn)),
          charge_amount: element(sv1, 2),
          units: element(sv1, 4),
          place_of_service: element(sv1, 5),
          diagnosis_ptr: element(sv1, 7)
        }
      end)

    # Institutional service lines
    inst_service_lines =
      sv2_segs
      |> Enum.with_index(1)
      |> Enum.map(fn {sv2, idx} ->
        proc = element(sv2, 2)
        %{
          line: idx,
          revenue_code: element(sv2, 1),
          procedure_code: component(proc, 2, txn_delimiters(txn)),
          charge_amount: element(sv2, 3),
          units: element(sv2, 5)
        }
      end)

    dates = extract_dtp_dates(dtp_segs)
    refs = extract_ref_codes(ref_segs)

    {:ok,
     %{
       transaction_type: "837",
       set_control_number: txn.control_number,
       bht_reference: if(bpr_like, do: element(bpr_like, 3)),
       bht_date: if(bpr_like, do: element(bpr_like, 4)),
       billing_provider: extract_nm1_provider(loop_2010aa),
       pay_to: extract_nm1_provider(loop_2010ab),
       subscriber: extract_nm1_entity(loop_2010ba),
       patient: extract_nm1_entity(loop_2010ca),
       claim: claim,
       diagnoses: diagnoses,
       service_lines: service_lines,
       institutional_service_lines: inst_service_lines,
       dates: dates,
       reference_numbers: refs,
       raw_transaction: txn
     }}
  end

  def extract_837(_), do: {:error, :not_837}

  # ---------------------------------------------------------------------------
  # 835 — ERA / Payment Advice
  # ---------------------------------------------------------------------------

  @doc """
  Extract a structured 835 (Health Care Claim Payment/Advice) from a transaction set.
  """
  @spec extract_835(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract_835(%{transaction_type: "835"} = txn) do
    bpr = get_segment(txn, "BPR")
    trn = get_segment(txn, "TRN")
    dtm = get_segment(txn, "DTM")
    n1_segs = get_segments(txn, "N1")
    clp_segs = get_segments(txn, "CLP")

    payer = find_n1_loop(n1_segs, "PR")
    payee = find_n1_loop(n1_segs, "PE")

    claims =
      Enum.map(clp_segs, fn clp ->
        %{
          claim_id: element(clp, 1),
          claim_status: expand_clp_status(element(clp, 2)),
          total_charge: element(clp, 3),
          payment_amount: element(clp, 4),
          patient_responsibility: element(clp, 5),
          claim_type: element(clp, 6),
          payer_claim_control: element(clp, 7),
          facility_type: element(clp, 8)
        }
      end)

    payment = %{
      transaction_type: "835",
      set_control_number: txn.control_number,
      payment_method: if(bpr, do: element(bpr, 1)),
      payment_amount: if(bpr, do: element(bpr, 2)),
      credit_debit: if(bpr, do: element(bpr, 3)),
      payment_method_code: if(bpr, do: element(bpr, 4)),
      check_eft_number: if(trn, do: element(trn, 2)),
      payer_id: if(trn, do: element(trn, 3)),
      check_date: if(dtm, do: element(dtm, 2)),
      payer: extract_n1_entity(payer),
      payee: extract_n1_entity(payee),
      claims: claims,
      raw_transaction: txn
    }

    {:ok, payment}
  end

  def extract_835(_), do: {:error, :not_835}

  # ---------------------------------------------------------------------------
  # 271 — Eligibility Response
  # ---------------------------------------------------------------------------

  @doc """
  Extract a structured 271 (Eligibility Benefit Response) from a transaction set.
  """
  @spec extract_271(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract_271(%{transaction_type: "271"} = txn) do
    nm1_segs = get_segments(txn, "NM1")
    eb_segs = get_segments(txn, "EB")
    dtp_segs = get_segments(txn, "DTP")
    msg_segs = get_segments(txn, "MSG")

    payer = find_nm1_loop(nm1_segs, "PR")
    subscriber = find_nm1_loop(nm1_segs, "IL")
    dependent = find_nm1_loop(nm1_segs, "1P")

    benefits =
      Enum.map(eb_segs, fn eb ->
        %{
          eligibility_code: element(eb, 1),
          eligibility_description: expand_eb_code(element(eb, 1)),
          coverage_level: element(eb, 2),
          service_type: element(eb, 3),
          insurance_type: element(eb, 4),
          plan_coverage_description: element(eb, 5),
          time_period_qualifier: element(eb, 6),
          amount: element(eb, 7),
          percent: element(eb, 8),
          quantity_qualifier: element(eb, 9),
          quantity: element(eb, 10),
          auth_required: element(eb, 13),
          in_network: element(eb, 11)
        }
      end)

    messages = Enum.map(msg_segs, &element(&1, 1))

    {:ok,
     %{
       transaction_type: "271",
       set_control_number: txn.control_number,
       payer: extract_nm1_entity(payer),
       subscriber: extract_nm1_entity(subscriber),
       dependent: extract_nm1_entity(dependent),
       benefits: benefits,
       dates: extract_dtp_dates(dtp_segs),
       messages: messages,
       raw_transaction: txn
     }}
  end

  def extract_271(_), do: {:error, :not_271}

  # ---------------------------------------------------------------------------
  # 270 — Eligibility Inquiry
  # ---------------------------------------------------------------------------

  @doc """
  Extract a structured 270 (Eligibility Benefit Inquiry) from a transaction set.
  """
  @spec extract_270(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract_270(%{transaction_type: "270"} = txn) do
    nm1_segs = get_segments(txn, "NM1")
    eq_segs = get_segments(txn, "EQ")
    dtp_segs = get_segments(txn, "DTP")

    payer = find_nm1_loop(nm1_segs, "PR")
    provider = find_nm1_loop(nm1_segs, "1P")
    subscriber = find_nm1_loop(nm1_segs, "IL")

    service_types = Enum.map(eq_segs, &element(&1, 1))

    {:ok,
     %{
       transaction_type: "270",
       set_control_number: txn.control_number,
       payer: extract_nm1_entity(payer),
       provider: extract_nm1_entity(provider),
       subscriber: extract_nm1_entity(subscriber),
       requested_service_types: service_types,
       dates: extract_dtp_dates(dtp_segs),
       raw_transaction: txn
     }}
  end

  def extract_270(_), do: {:error, :not_270}

  # ---------------------------------------------------------------------------
  # 276 — Claim Status Request
  # ---------------------------------------------------------------------------

  @doc """
  Extract a structured 276 (Health Care Claim Status Request).
  """
  @spec extract_276(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract_276(%{transaction_type: "276"} = txn) do
    nm1_segs = get_segments(txn, "NM1")
    trn_segs = get_segments(txn, "TRN")
    dtp_segs = get_segments(txn, "DTP")

    payer = find_nm1_loop(nm1_segs, "PR")
    provider = find_nm1_loop(nm1_segs, "1P")
    subscriber = find_nm1_loop(nm1_segs, "IL")

    claims =
      Enum.map(trn_segs, fn trn ->
        %{
          trace_type: element(trn, 1),
          claim_id: element(trn, 2),
          originating_company: element(trn, 3),
          reference_id: element(trn, 4)
        }
      end)

    {:ok,
     %{
       transaction_type: "276",
       set_control_number: txn.control_number,
       payer: extract_nm1_entity(payer),
       provider: extract_nm1_entity(provider),
       subscriber: extract_nm1_entity(subscriber),
       claims: claims,
       dates: extract_dtp_dates(dtp_segs),
       raw_transaction: txn
     }}
  end

  def extract_276(_), do: {:error, :not_276}

  # ---------------------------------------------------------------------------
  # 277 — Claim Status Response
  # ---------------------------------------------------------------------------

  @doc """
  Extract a structured 277 (Health Care Claim Status Response).
  """
  @spec extract_277(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract_277(%{transaction_type: "277"} = txn) do
    nm1_segs = get_segments(txn, "NM1")
    svc_segs = get_segments(txn, "SVC")
    stc_segs = get_segments(txn, "STC")
    trn_segs = get_segments(txn, "TRN")
    dtp_segs = get_segments(txn, "DTP")

    payer = find_nm1_loop(nm1_segs, "PR")
    provider = find_nm1_loop(nm1_segs, "1P")
    subscriber = find_nm1_loop(nm1_segs, "IL")

    statuses =
      Enum.map(stc_segs, fn stc ->
        status_info = element(stc, 1)
        %{
          status_category: component(status_info, 1, txn_delimiters(txn)),
          status_code: component(status_info, 2, txn_delimiters(txn)),
          action_code: component(status_info, 3, txn_delimiters(txn)),
          effective_date: element(stc, 2),
          action_code_2: element(stc, 3),
          monetary_amount: element(stc, 4),
          entity_id: element(stc, 8)
        }
      end)

    services =
      Enum.map(svc_segs, fn svc ->
        proc = element(svc, 1)
        %{
          procedure_code: component(proc, 2, txn_delimiters(txn)),
          charge_amount: element(svc, 2),
          payment_amount: element(svc, 3)
        }
      end)

    {:ok,
     %{
       transaction_type: "277",
       set_control_number: txn.control_number,
       payer: extract_nm1_entity(payer),
       provider: extract_nm1_entity(provider),
       subscriber: extract_nm1_entity(subscriber),
       claim_statuses: statuses,
       service_lines: services,
       trace_numbers: Enum.map(trn_segs, &element(&1, 2)),
       dates: extract_dtp_dates(dtp_segs),
       raw_transaction: txn
     }}
  end

  def extract_277(_), do: {:error, :not_277}

  # ---------------------------------------------------------------------------
  # 834 — Benefit Enrollment
  # ---------------------------------------------------------------------------

  @doc """
  Extract a structured 834 (Benefit Enrollment and Maintenance).
  """
  @spec extract_834(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract_834(%{transaction_type: "834"} = txn) do
    bgn = get_segment(txn, "BGN")
    nm1_segs = get_segments(txn, "NM1")
    ins_segs = get_segments(txn, "INS")
    dtp_segs = get_segments(txn, "DTP")
    hd_segs = get_segments(txn, "HD")

    sponsor = find_nm1_loop(nm1_segs, "P5")
    payer = find_nm1_loop(nm1_segs, "IN")

    members =
      Enum.map(ins_segs, fn ins ->
        %{
          insured_indicator: element(ins, 1),
          individual_relationship: element(ins, 2),
          maintenance_type: element(ins, 3),
          maintenance_reason: element(ins, 4),
          benefit_status: element(ins, 5),
          employment_status: element(ins, 8),
          student_status: element(ins, 9),
          handicap: element(ins, 10)
        }
      end)

    coverage =
      Enum.map(hd_segs, fn hd ->
        %{
          maintenance_type: element(hd, 1),
          insurance_line: element(hd, 3),
          plan_coverage_description: element(hd, 4),
          coverage_level: element(hd, 5)
        }
      end)

    {:ok,
     %{
       transaction_type: "834",
       set_control_number: txn.control_number,
       transaction_set_purpose: if(bgn, do: element(bgn, 1)),
       reference_number: if(bgn, do: element(bgn, 2)),
       file_date: if(bgn, do: element(bgn, 3)),
       sponsor: extract_nm1_entity(sponsor),
       payer: extract_nm1_entity(payer),
       members: members,
       coverage: coverage,
       dates: extract_dtp_dates(dtp_segs),
       raw_transaction: txn
     }}
  end

  def extract_834(_), do: {:error, :not_834}

  # ---------------------------------------------------------------------------
  # Auto-dispatch
  # ---------------------------------------------------------------------------

  @doc """
  Automatically extract the first transaction set using the appropriate extractor.
  """
  @spec extract_first(t()) :: {:ok, map()} | {:error, term()}
  def extract_first(%__MODULE__{transaction_sets: [txn | _]}), do: extract(txn)
  def extract_first(_), do: {:error, :no_transactions}

  @doc """
  Dispatch to the correct extractor based on transaction_type.
  """
  @spec extract(transaction_set()) :: {:ok, map()} | {:error, term()}
  def extract(%{transaction_type: "837"} = txn), do: extract_837(txn)
  def extract(%{transaction_type: "835"} = txn), do: extract_835(txn)
  def extract(%{transaction_type: "271"} = txn), do: extract_271(txn)
  def extract(%{transaction_type: "270"} = txn), do: extract_270(txn)
  def extract(%{transaction_type: "276"} = txn), do: extract_276(txn)
  def extract(%{transaction_type: "277"} = txn), do: extract_277(txn)
  def extract(%{transaction_type: "834"} = txn), do: extract_834(txn)
  def extract(%{transaction_type: t}), do: {:error, {:unsupported_transaction_type, t}}
  def extract(_), do: {:error, :unknown_transaction}

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  defp extract_delimiters(raw) when byte_size(raw) >= 106 do
    # ISA segment is always exactly 106 chars
    # Element separator is position 3 (0-based)
    # Component separator is position 104
    # Repetition separator is position 82
    # Segment terminator is position 105

    <<_isa::binary-3, elem_sep::binary-1, _rest_isa::binary-98, rep_sep::binary-1, _::binary-11, comp_sep::binary-1, seg_term::binary-1, _::binary>> = raw

    {:ok,
     %{
       element: elem_sep,
       component: comp_sep,
       repetition: rep_sep,
       segment: seg_term
     }}
  rescue
    _ ->
      {:ok, %{element: "*", component: ":", repetition: "^", segment: "~"}}
  end

  defp extract_delimiters(_) do
    {:ok, %{element: "*", component: ":", repetition: "^", segment: "~"}}
  end

  defp split_segments(raw, %{segment: seg_term}) do
    raw
    |> String.split(seg_term)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&parse_raw_segment(&1))
  end

  defp parse_raw_segment(raw_seg) do
    # Element separator detected from ISA; use generic * if segment has no *
    parts = String.split(raw_seg, "*")
    name = hd(parts)
    %{name: name, elements: tl(parts), raw: raw_seg}
  end

  defp parse_envelope(segments, delimiters) do
    isa = Enum.find(segments, &(&1.name == "ISA"))
    iea = Enum.find(segments, &(&1.name == "IEA"))

    if is_nil(isa) do
      {:error, :no_isa}
    else
      isa_map = %{
        sender_id: Enum.at(isa.elements, 5),
        receiver_id: Enum.at(isa.elements, 7),
        date: Enum.at(isa.elements, 8),
        time: Enum.at(isa.elements, 9),
        control_number: Enum.at(isa.elements, 12),
        ack_requested: Enum.at(isa.elements, 13),
        usage: Enum.at(isa.elements, 14)
      }

      {groups, txns} = extract_groups_and_transactions(segments, delimiters)

      {:ok,
       %__MODULE__{
         isa: isa_map,
         iea: if(iea, do: %{control_number: Enum.at(iea.elements, 1)}),
         functional_groups: groups,
         transaction_sets: txns,
         delimiters: delimiters,
         raw: nil
       }}
    end
  end

  defp extract_groups_and_transactions(segments, delimiters) do
    {groups, txns, _current_gs, _current_st, _current_segs, _in_txn} =
      Enum.reduce(segments, {[], [], nil, nil, [], false}, fn seg, {groups, txns, cur_gs, cur_st, cur_segs, in_txn} ->
        case seg.name do
          "GS" ->
            gs = %{
              functional_id: Enum.at(seg.elements, 0),
              sender: Enum.at(seg.elements, 1),
              receiver: Enum.at(seg.elements, 2),
              date: Enum.at(seg.elements, 3),
              time: Enum.at(seg.elements, 4),
              control_number: Enum.at(seg.elements, 5),
              version: Enum.at(seg.elements, 7)
            }
            {groups, txns, gs, cur_st, [], in_txn}

          "GE" ->
            updated_groups = if cur_gs, do: [cur_gs | groups], else: groups
            {updated_groups, txns, nil, cur_st, [], in_txn}

          "ST" ->
            txn_type = extract_txn_type(Enum.at(seg.elements, 0))
            control_num = Enum.at(seg.elements, 1)
            st = %{type: txn_type, control_number: control_num}
            {groups, txns, cur_gs, st, [seg], true}

          "SE" ->
            if cur_st && in_txn do
              all_segs = Enum.reverse([seg | cur_segs])
              txn = %{
                transaction_type: cur_st.type,
                control_number: cur_st.control_number,
                segments: all_segs,
                delimiters: delimiters,
                raw_segments: Enum.map(all_segs, & &1.raw)
              }
              {groups, [txn | txns], cur_gs, nil, [], false}
            else
              {groups, txns, cur_gs, cur_st, cur_segs, false}
            end

          _ ->
            if in_txn do
              {groups, txns, cur_gs, cur_st, [seg | cur_segs], true}
            else
              {groups, txns, cur_gs, cur_st, cur_segs, in_txn}
            end
        end
      end)

    {Enum.reverse(groups), Enum.reverse(txns)}
  end

  defp extract_txn_type("837"), do: "837"
  defp extract_txn_type("835"), do: "835"
  defp extract_txn_type("270"), do: "270"
  defp extract_txn_type("271"), do: "271"
  defp extract_txn_type("276"), do: "276"
  defp extract_txn_type("277"), do: "277"
  defp extract_txn_type("834"), do: "834"
  defp extract_txn_type(code), do: code

  defp find_nm1_loop(nm1_segs, qualifier) do
    Enum.find(nm1_segs, fn nm1 ->
      Enum.at(nm1.elements, 0) == qualifier
    end)
  end

  defp find_n1_loop(n1_segs, qualifier) do
    Enum.find(n1_segs, fn n1 ->
      Enum.at(n1.elements, 0) == qualifier
    end)
  end

  defp extract_nm1_entity(nil), do: nil
  defp extract_nm1_entity(nm1) do
    %{
      entity_qualifier: Enum.at(nm1.elements, 0),
      name: Enum.at(nm1.elements, 1),
      first_name: Enum.at(nm1.elements, 2),
      middle_name: Enum.at(nm1.elements, 3),
      id_qualifier: Enum.at(nm1.elements, 7),
      id: Enum.at(nm1.elements, 8)
    }
  end

  defp extract_nm1_provider(nil), do: nil
  defp extract_nm1_provider(nm1) do
    entity = extract_nm1_entity(nm1)
    Map.put(entity, :npi, if(Enum.at(nm1.elements, 7) == "XX", do: Enum.at(nm1.elements, 8)))
  end

  defp extract_n1_entity(nil), do: nil
  defp extract_n1_entity(n1) do
    %{
      entity_qualifier: Enum.at(n1.elements, 0),
      name: Enum.at(n1.elements, 1),
      id_qualifier: Enum.at(n1.elements, 2),
      id: Enum.at(n1.elements, 3)
    }
  end

  defp extract_dtp_dates(dtp_segs) do
    Enum.reduce(dtp_segs, %{}, fn dtp, acc ->
      qualifier = Enum.at(dtp.elements, 0)
      date = Enum.at(dtp.elements, 2)
      Map.put(acc, expand_dtp_qualifier(qualifier), date)
    end)
  end

  defp extract_ref_codes(ref_segs) do
    Enum.map(ref_segs, fn ref ->
      %{
        qualifier: Enum.at(ref.elements, 0),
        value: Enum.at(ref.elements, 1),
        description: Enum.at(ref.elements, 2)
      }
    end)
  end

  defp txn_delimiters(%{delimiters: d}), do: d
  defp txn_delimiters(_), do: %{component: ":"}

  defp expand_dtp_qualifier("096"), do: :arrival_date
  defp expand_dtp_qualifier("435"), do: :admission_date
  defp expand_dtp_qualifier("096"), do: :discharge_date
  defp expand_dtp_qualifier("472"), do: :service_date
  defp expand_dtp_qualifier("439"), do: :accident_date
  defp expand_dtp_qualifier("050"), do: :received_date
  defp expand_dtp_qualifier("232"), do: :claim_statement_period_start
  defp expand_dtp_qualifier("233"), do: :claim_statement_period_end
  defp expand_dtp_qualifier("405"), do: :production_date
  defp expand_dtp_qualifier(code), do: code

  defp expand_clp_status("1"), do: "Processed as Primary"
  defp expand_clp_status("2"), do: "Processed as Secondary"
  defp expand_clp_status("3"), do: "Processed as Tertiary"
  defp expand_clp_status("4"), do: "Denied"
  defp expand_clp_status("19"), do: "Processed as Primary, Forwarded to Additional Payer"
  defp expand_clp_status("20"), do: "Processed as Secondary, Forwarded to Additional Payer"
  defp expand_clp_status("21"), do: "Reversal of Previous Payment"
  defp expand_clp_status("22"), do: "Payment Denied, not Group Health Plan"
  defp expand_clp_status("23"), do: "Predetermination Pricing Only"
  defp expand_clp_status(code), do: code

  defp expand_eb_code("1"), do: "Active Coverage"
  defp expand_eb_code("2"), do: "Active - Full Risk Capitation"
  defp expand_eb_code("3"), do: "Active - Services Capitated"
  defp expand_eb_code("4"), do: "Active - Services Capitated to Primary Care Physician"
  defp expand_eb_code("5"), do: "Active - Pending Investigation"
  defp expand_eb_code("6"), do: "Inactive"
  defp expand_eb_code("7"), do: "Inactive - Pending Eligibility Update"
  defp expand_eb_code("8"), do: "Inactive - Pending Investigation"
  defp expand_eb_code("A"), do: "Co-Insurance"
  defp expand_eb_code("B"), do: "Co-Payment"
  defp expand_eb_code("C"), do: "Deductible"
  defp expand_eb_code("D"), do: "Benefit Description"
  defp expand_eb_code("E"), do: "Exclusions"
  defp expand_eb_code("F"), do: "Limitations"
  defp expand_eb_code("G"), do: "Out of Pocket (Stop Loss)"
  defp expand_eb_code("H"), do: "Unlimited"
  defp expand_eb_code("I"), do: "Non-Covered"
  defp expand_eb_code("J"), do: "Cost Containment"
  defp expand_eb_code("K"), do: "Reserve"
  defp expand_eb_code("L"), do: "Primary Care Provider"
  defp expand_eb_code("M"), do: "Pre-existing Condition"
  defp expand_eb_code("MC"), do: "Managed Care Coordinator"
  defp expand_eb_code("N"), do: "Services Restricted to Following Provider"
  defp expand_eb_code("O"), do: "Not Deemed a Medical Necessity"
  defp expand_eb_code("P"), do: "Benefit Disclaimer"
  defp expand_eb_code("Q"), do: "Second Surgical Opinion Required"
  defp expand_eb_code("R"), do: "Other or Additional Payor"
  defp expand_eb_code("S"), do: "Prior Year(s) History"
  defp expand_eb_code("T"), do: "Card(s) Reported Lost/Stolen"
  defp expand_eb_code("U"), do: "Contact Following Entity for Eligibility or Benefit Information"
  defp expand_eb_code("V"), do: "Cannot Process"
  defp expand_eb_code("W"), do: "Other"
  defp expand_eb_code("X"), do: "Health Care Facility"
  defp expand_eb_code("Y"), do: "Spend Down"
  defp expand_eb_code(code), do: code
end
