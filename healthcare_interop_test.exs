defmodule HealthcareInteropTest do
  use ExUnit.Case, async: true
  doctest HealthcareInterop

  alias HealthcareInterop.FHIR
  alias HealthcareInterop.HL7
  alias HealthcareInterop.X12

  # ===========================================================================
  # FHIR Tests
  # ===========================================================================

  describe "FHIR.parse_bundle/1" do
    test "parses a searchset bundle" do
      bundle = %{
        "resourceType" => "Bundle",
        "type" => "searchset",
        "total" => 2,
        "id" => "test-bundle-001",
        "link" => [
          %{"relation" => "self", "url" => "https://fhir.example.com/Patient"},
          %{"relation" => "next", "url" => "https://fhir.example.com/Patient?_page=2"}
        ],
        "entry" => [
          %{
            "fullUrl" => "https://fhir.example.com/Patient/1",
            "resource" => %{"resourceType" => "Patient", "id" => "1"}
          },
          %{
            "fullUrl" => "https://fhir.example.com/Patient/2",
            "resource" => %{"resourceType" => "Patient", "id" => "2"}
          }
        ]
      }

      result = FHIR.parse_bundle(bundle)

      assert result.type == "searchset"
      assert result.total == 2
      assert length(result.entries) == 2
      assert length(result.resources) == 2
      assert result.links["next"] == "https://fhir.example.com/Patient?_page=2"
      assert result.links["self"] == "https://fhir.example.com/Patient"
    end

    test "handles empty bundle" do
      bundle = %{
        "resourceType" => "Bundle",
        "type" => "searchset",
        "total" => 0,
        "entry" => []
      }

      result = FHIR.parse_bundle(bundle)
      assert result.entries == []
      assert result.resources == []
      assert result.total == 0
    end
  end

  describe "FHIR.parse_patient/1" do
    test "extracts demographics from a Patient resource" do
      patient = %{
        "resourceType" => "Patient",
        "id" => "patient-001",
        "active" => true,
        "name" => [
          %{
            "use" => "official",
            "family" => "Smith",
            "given" => ["John", "Michael"]
          }
        ],
        "telecom" => [
          %{"system" => "phone", "value" => "555-867-5309", "use" => "home"},
          %{"system" => "email", "value" => "john.smith@example.com"}
        ],
        "gender" => "male",
        "birthDate" => "1985-04-12",
        "address" => [
          %{
            "line" => ["123 Main St"],
            "city" => "Springfield",
            "state" => "IL",
            "postalCode" => "62701"
          }
        ],
        "identifier" => [
          %{
            "type" => %{
              "coding" => [%{"code" => "MR"}]
            },
            "value" => "MRN-98765"
          }
        ]
      }

      result = FHIR.parse_patient(patient)

      assert result.id == "patient-001"
      assert result.family_name == "Smith"
      assert result.given_names == ["John", "Michael"]
      assert result.full_name == "John Michael Smith"
      assert result.gender == "male"
      assert result.birth_date == "1985-04-12"
      assert result.phone == "555-867-5309"
      assert result.email == "john.smith@example.com"
      assert result.mrn == "MRN-98765"
      assert result.active == true
    end
  end

  describe "FHIR.parse_observation/1" do
    test "extracts numeric observation value" do
      obs = %{
        "resourceType" => "Observation",
        "id" => "obs-001",
        "status" => "final",
        "code" => %{
          "coding" => [
            %{"system" => "http://loinc.org", "code" => "8867-4", "display" => "Heart rate"}
          ],
          "text" => "Heart rate"
        },
        "valueQuantity" => %{
          "value" => 72,
          "unit" => "beats/min",
          "system" => "http://unitsofmeasure.org",
          "code" => "/min"
        },
        "effectiveDateTime" => "2024-01-15T14:30:00Z",
        "subject" => %{"reference" => "Patient/patient-001"}
      }

      result = FHIR.parse_observation(obs)

      assert result.id == "obs-001"
      assert result.status == "final"
      assert result.code == "Heart rate"
      assert result.code_value == "8867-4"
      assert result.value == 72
      assert result.unit == "beats/min"
      assert result.subject_ref == "Patient/patient-001"
    end

    test "extracts string observation value" do
      obs = %{
        "resourceType" => "Observation",
        "id" => "obs-002",
        "status" => "final",
        "code" => %{"text" => "Comments"},
        "valueString" => "Patient reports feeling well"
      }

      result = FHIR.parse_observation(obs)
      assert result.value == "Patient reports feeling well"
    end
  end

  describe "FHIR.get_field/2" do
    test "traverses nested path" do
      resource = %{
        "code" => %{
          "coding" => [
            %{"system" => "http://loinc.org", "code" => "8867-4"}
          ]
        }
      }

      assert FHIR.get_field(resource, "code.coding.0.code") == "8867-4"
      assert FHIR.get_field(resource, "code.coding.0.system") == "http://loinc.org"
      assert FHIR.get_field(resource, "missing.path") == nil
    end
  end

  describe "FHIR.parse_condition/1" do
    test "extracts ICD-10 and SNOMED codes" do
      condition = %{
        "resourceType" => "Condition",
        "id" => "cond-001",
        "clinicalStatus" => %{
          "coding" => [%{"code" => "active"}]
        },
        "verificationStatus" => %{
          "coding" => [%{"code" => "confirmed"}]
        },
        "code" => %{
          "coding" => [
            %{"system" => "http://hl7.org/fhir/sid/icd-10-cm", "code" => "E11.9"},
            %{"system" => "http://snomed.info/sct", "code" => "73211009", "display" => "Diabetes mellitus"}
          ],
          "text" => "Type 2 Diabetes"
        },
        "subject" => %{"reference" => "Patient/patient-001"},
        "recordedDate" => "2023-06-01"
      }

      result = FHIR.parse_condition(condition)

      assert result.id == "cond-001"
      assert result.clinical_status == "active"
      assert result.verification_status == "confirmed"
      assert result.icd10_code == "E11.9"
      assert result.snomed_code == "73211009"
      assert result.code == "Type 2 Diabetes"
    end
  end

  # ===========================================================================
  # HL7 Tests
  # ===========================================================================

  @adt_a01 """
  MSH|^~\\&|EPIC|UNIVERSITY_HOSPITAL|RELAY|RELAY|20240115120000||ADT^A01^ADT_A01|MSG20240115001|P|2.5|||AL|NE|\rEVN|A01|20240115120000|||1234567^Doctor^John^A^MD^^^NPI\rPID|1||987654321^^^HOSPITAL^MR||Smith^Jane^Marie||19780512|F|||456 Oak Lane^^Springfield^IL^62702^USA|||||||W|NON|SSN123456789\rPV1|1|I|ICU^101^A^UNIVERSITY_HOSPITAL||||1234567^Doctor^John^A^MD|||MED|||||A|1234567^Doctor^John^A^MD||SELFPAY|||||||||||||||||||UNIVERSITY_HOSPITAL|V|20240115120000\rIN1|1|BCBS001^Blue Cross Blue Shield|BCBS|Blue Cross Blue Shield|||||||20240101|20241231\rDG1|1|ICD10|J18.9^Pneumonia, unspecified organism^ICD10CM||20240115|A\r
  """

  describe "HL7.parse/1" do
    test "parses an ADT A01 message" do
      {:ok, msg} = HL7.parse(@adt_a01)

      assert msg.message_type == "ADT"
      assert msg.event == "A01"
      assert msg.sending_app == "EPIC"
      assert msg.sending_facility == "UNIVERSITY_HOSPITAL"
      assert msg.version == "2.5"
      assert is_list(msg.segments)
      assert length(msg.segments) > 0
    end

    test "returns error for invalid message" do
      assert {:error, _} = HL7.parse("NOT_AN_HL7_MESSAGE")
    end

    test "returns error for non-binary" do
      assert {:error, :invalid_input} = HL7.parse(12345)
    end
  end

  describe "HL7.extract_patient/1" do
    test "extracts patient demographics from PID" do
      {:ok, msg} = HL7.parse(@adt_a01)
      {:ok, patient} = HL7.extract_patient(msg)

      assert patient.last_name == "Smith"
      assert patient.first_name == "Jane"
      assert patient.middle_name == "Marie"
      assert patient.gender == "Female"
      assert patient.mrn == "987654321"
    end
  end

  describe "HL7.extract_visit/1" do
    test "extracts visit info from PV1" do
      {:ok, msg} = HL7.parse(@adt_a01)
      {:ok, visit} = HL7.extract_visit(msg)

      assert visit.patient_class == "I"
      assert visit.patient_location.point_of_care == "ICU"
      assert visit.patient_location.room == "101"
      assert visit.patient_location.bed == "A"
    end
  end

  describe "HL7.extract_diagnoses/1" do
    test "extracts DG1 diagnosis codes" do
      {:ok, msg} = HL7.parse(@adt_a01)
      diagnoses = HL7.extract_diagnoses(msg)

      assert length(diagnoses) == 1
      [dx] = diagnoses
      assert dx.code == "J18.9"
      assert dx.coding_system == "ICD10CM"
      assert dx.diagnosis_type == "A"
    end
  end

  describe "HL7.extract_insurance/1" do
    test "extracts IN1 insurance segments" do
      {:ok, msg} = HL7.parse(@adt_a01)
      insurances = HL7.extract_insurance(msg)

      assert length(insurances) == 1
      [ins] = insurances
      assert ins.company_name == "Blue Cross Blue Shield"
    end
  end

  @oru_r01 """
  MSH|^~\\&|LAB|CITY_HOSPITAL|EHR|CITY_HOSPITAL|20240115143000||ORU^R01^ORU_R01|LAB20240115001|P|2.5\rPID|1||123456^^^HOSPITAL^MR||Johnson^Robert||19650301|M\rOBR|1|ORD001|FIL001|2093-3^Cholesterol [Mass/Volume] in Serum or Plasma^LN|||20240115120000\rOBX|1|NM|2093-3^Cholesterol^LN||185|mg/dL|<200|N|||F||20240115143000\rOBX|2|NM|2085-9^Cholesterol in HDL [Mass/Volume] in Serum or Plasma^LN||55|mg/dL|>40|N|||F||20240115143000\r
  """

  describe "HL7.extract_observations/1" do
    test "extracts OBX segments from ORU" do
      {:ok, msg} = HL7.parse(@oru_r01)
      observations = HL7.extract_observations(msg)

      assert length(observations) == 2
      [chol, hdl] = observations

      assert chol.observation_id == "2093-3"
      assert chol.value == "185"
      assert chol.result_status == "F"

      assert hdl.observation_id == "2085-9"
      assert hdl.value == "55"
    end
  end

  describe "HL7.get_segment/2" do
    test "returns first matching segment" do
      {:ok, msg} = HL7.parse(@adt_a01)
      msh = HL7.get_segment(msg, "MSH")
      assert msh.name == "MSH"
    end

    test "returns nil for missing segment" do
      {:ok, msg} = HL7.parse(@adt_a01)
      assert nil == HL7.get_segment(msg, "ZZZ")
    end
  end

  describe "HL7.build_ack/2" do
    test "generates a valid ACK message" do
      {:ok, msg} = HL7.parse(@adt_a01)
      ack = HL7.build_ack(msg, "AA")

      assert String.starts_with?(ack, "MSH|")
      assert String.contains?(ack, "MSA|AA|MSG20240115001")
      assert String.contains?(ack, "ADT^A01")
    end
  end

  # ===========================================================================
  # X12 Tests
  # ===========================================================================

  @x12_837 "ISA*00*          *00*          *ZZ*SENDER123      *ZZ*RECEIVER456    *230601*1200*^*00501*000000001*0*P*:~GS*HC*SENDER123*RECEIVER456*20230601*1200*1*X*005010X222A1~ST*837*0001*005010X222A1~BHT*0019*00*CLAIM001*20230601*1200*CH~NM1*85*2*SPRINGFIELD MEDICAL GROUP*****XX*1234567890~CLM*CLAIM-2024-001*1500***11:B:1*Y*A*Y*I~HI*ABK:E11.9~SV1*HC:99213*150*UN*1*11**1~DTP*472*D8*20230601~SE*10*0001~GE*1*1~IEA*1*000000001~"

  describe "X12.parse/1" do
    test "parses an 837 transaction" do
      {:ok, envelope} = X12.parse(@x12_837)

      assert envelope.isa.sender_id != nil
      assert length(envelope.transaction_sets) == 1
      [txn] = envelope.transaction_sets
      assert txn.transaction_type == "837"
      assert txn.control_number == "0001"
    end

    test "returns error for invalid X12" do
      assert {:error, :no_isa} = X12.parse("INVALID*DATA*HERE~")
    end

    test "returns error for non-binary" do
      assert {:error, :invalid_input} = X12.parse(nil)
    end
  end

  describe "X12.extract_837/1" do
    test "extracts claim details from 837" do
      {:ok, envelope} = X12.parse(@x12_837)
      [txn] = envelope.transaction_sets
      {:ok, claim} = X12.extract_837(txn)

      assert claim.transaction_type == "837"
      assert claim.claim.claim_id == "CLAIM-2024-001"
      assert claim.claim.total_charge == "1500"
      assert length(claim.diagnoses) >= 1
      assert hd(claim.diagnoses).code == "E11.9"
    end
  end

  @x12_835 "ISA*00*          *00*          *ZZ*BCBS           *ZZ*PROVIDER       *230601*1500*^*00501*000000002*0*P*:~GS*HP*BCBS*PROVIDER*20230601*1500*2*X*005010X221A1~ST*835*0002~BPR*I*1250.00*C*CHK************20230601~TRN*1*CHECK98765*1234567890~DTM*405*20230601~N1*PR*BLUE CROSS BLUE SHIELD*XV*BCBS001~N1*PE*SPRINGFIELD MEDICAL*XX*1234567890~CLP*CLAIM-2024-001*1*1500.00*1250.00*250.00*HC~SE*12*0002~GE*1*2~IEA*1*000000002~"

  describe "X12.extract_835/1" do
    test "extracts payment details from 835" do
      {:ok, envelope} = X12.parse(@x12_835)
      [txn] = envelope.transaction_sets
      {:ok, payment} = X12.extract_835(txn)

      assert payment.transaction_type == "835"
      assert payment.payment_amount == "1250.00"
      assert payment.check_eft_number == "CHECK98765"
      assert payment.payer.name == "BLUE CROSS BLUE SHIELD"
      assert length(payment.claims) == 1
      assert hd(payment.claims).claim_id == "CLAIM-2024-001"
      assert hd(payment.claims).payment_amount == "1250.00"
      assert hd(payment.claims).claim_status == "Processed as Primary"
    end
  end

  @x12_271 "ISA*00*          *00*          *ZZ*BCBS           *ZZ*PROVIDER       *230601*1000*^*00501*000000003*0*P*:~GS*HB*BCBS*PROVIDER*20230601*1000*3*X*005010X279A1~ST*271*0003~BHT*0022*11*TRN001*20230601*1000~NM1*PR*2*BLUE CROSS BLUE SHIELD*****PI*BCBS001~NM1*1P*2*SPRINGFIELD MEDICAL*****XX*1234567890~NM1*IL*1*DOE*JANE****MI*MEMBER001~EB*1**30*HM*PREMIUM HMO PLAN~EB*C**30**DEDUCTIBLE*29*500.00~EB*G**30**OUT OF POCKET*29*1500.00~SE*12*0003~GE*1*3~IEA*1*000000003~"

  describe "X12.extract_271/1" do
    test "extracts eligibility from 271" do
      {:ok, envelope} = X12.parse(@x12_271)
      [txn] = envelope.transaction_sets
      {:ok, eligibility} = X12.extract_271(txn)

      assert eligibility.transaction_type == "271"
      assert eligibility.subscriber.name == "DOE"
      assert eligibility.payer.name == "BLUE CROSS BLUE SHIELD"
      assert length(eligibility.benefits) == 3

      [active | rest] = eligibility.benefits
      assert active.eligibility_code == "1"
      assert active.eligibility_description == "Active Coverage"

      [deductible | _] = rest
      assert deductible.eligibility_code == "C"
      assert deductible.amount == "500.00"
    end
  end

  describe "X12.extract/1 auto-dispatch" do
    test "dispatches 837 correctly" do
      {:ok, envelope} = X12.parse(@x12_837)
      [txn] = envelope.transaction_sets
      {:ok, result} = X12.extract(txn)
      assert result.transaction_type == "837"
    end

    test "dispatches 835 correctly" do
      {:ok, envelope} = X12.parse(@x12_835)
      [txn] = envelope.transaction_sets
      {:ok, result} = X12.extract(txn)
      assert result.transaction_type == "835"
    end
  end

  describe "X12.get_segments/2" do
    test "returns all matching segments" do
      {:ok, envelope} = X12.parse(@x12_837)
      [txn] = envelope.transaction_sets
      nm1s = X12.get_segments(txn, "NM1")
      assert is_list(nm1s)
      assert length(nm1s) >= 1
    end
  end
end
