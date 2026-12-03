defmodule AoqLayoutDriftCourt do
  @moduledoc """
  R1-I S1 drift court: the graph is the spec.

  Parses the landed ontology TTL
  (`ggen-marketplace/packs/aoq-pack/ontology.ttl`) and asserts
  field-by-field equality with the generated twin
  `Smalt.Aoq.GeneratedAoqHeaderLayout.header_fields/0` — the same law
  cgap-aoq's `tests/aoq1_layout_drift_court.rs` enforces on the Rust
  side. Anti-vacuity legs mutate a COPY of the TTL (offset drift,
  wireKind drift, version drift) and demand a RED: a court that cannot
  flip is FAIL.
  """

  use ExUnit.Case, async: true

  alias Smalt.Aoq.GeneratedAoqHeaderLayout

  @smalt_root Path.expand("../..", __DIR__)
  @marketplace_root System.get_env("GGEN_MARKETPLACE_ROOT") ||
                      Path.expand("../ggen-marketplace", @smalt_root)
  @ontology_path Path.join(@marketplace_root, "packs/aoq-pack/ontology.ttl")
  # Loud typed skip (reported by ExUnit with this reason) when the sibling is absent.
  @ontology_skip if File.regular?(@ontology_path),
                   do: false,
                   else:
                     "SKIP[ONTOLOGY_ABSENT]: #{@ontology_path} missing; set GGEN_MARKETPLACE_ROOT"

  # ── graph-vs-twin equality ──────────────────────────────────────────

  @tag skip: @ontology_skip
  test "landed ontology field table == generated twin, field by field" do
    ttl = File.read!(@ontology_path)
    graph_fields = parse_header_fields!(ttl)

    twin_fields =
      GeneratedAoqHeaderLayout.header_fields()
      |> Enum.map(&%{rust_name: &1.rust_name, offset: &1.offset, size_bytes: &1.size_bytes, wire_kind: to_string(&1.wire_kind) |> String.replace("_", "-")})

    assert graph_fields == twin_fields,
           "ontology vs generated twin drift: graph=#{inspect(graph_fields)} twin=#{inspect(twin_fields)}"

    assert GeneratedAoqHeaderLayout.contiguity_verified?()
    assert GeneratedAoqHeaderLayout.size_bytes() == 64
    assert GeneratedAoqHeaderLayout.magic() == 0x414F_5131
    assert GeneratedAoqHeaderLayout.version() == 3
    assert GeneratedAoqHeaderLayout.digest_span() == {0, 60}
  end

  # ── intent (16 B) / page (28 B) headers (FNOX-SJ-AOQF-4) ────────────

  @tag skip: @ontology_skip
  test "ontology intent/page chains == Frame layout tables" do
    ttl = File.read!(@ontology_path)
    assert parse_sub_header!(ttl, "hfi") == Smalt.Aoq.Frame.intent_layout()
    assert parse_sub_header!(ttl, "hfp") == Smalt.Aoq.Frame.page_layout()
    assert Enum.sum(Enum.map(Smalt.Aoq.Frame.intent_layout(), &elem(&1, 2))) == 16
    assert Enum.sum(Enum.map(Smalt.Aoq.Frame.page_layout(), &elem(&1, 2))) == 28
  end

  @tag skip: @ontology_skip
  test "anti-vacuity: perturbed intent offset in graph differs from Frame table" do
    ttl =
      mutate_ttl(
        "aoq:offset 12 ; aoq:sizeBytes 4 ; aoq:wireKind \"fnv1a32\" ;\n    aoq:cName \"intent_digest\"",
        "aoq:offset 11 ; aoq:sizeBytes 4 ; aoq:wireKind \"fnv1a32\" ;\n    aoq:cName \"intent_digest\""
      )

    refute parse_sub_header!(ttl, "hfi") == Smalt.Aoq.Frame.intent_layout()
  end

  test "Frame round-trip: intent is 16 bytes, page is 28 bytes, decode(encode(x)) == x" do
    intent = %{magic: 0xAABBCCDD, version: 1, flags: 0x0102, intent_id: 77}
    page = %{magic: 0x11223344, version: 1, flags: 3, page_ordinal: 4, page_count: 9, payload_len: 1024}

    assert byte_size(Smalt.Aoq.Frame.encode_intent(intent)) == 16
    assert byte_size(Smalt.Aoq.Frame.encode_page(page)) == 28
    assert {:ok, ^intent} = Smalt.Aoq.Frame.decode_intent(Smalt.Aoq.Frame.encode_intent(intent))
    assert {:ok, ^page} = Smalt.Aoq.Frame.decode_page(Smalt.Aoq.Frame.encode_page(page))

    <<first, rest::binary>> = Smalt.Aoq.Frame.encode_intent(intent)
    flipped = <<Bitwise.bxor(first, 1), rest::binary>>
    assert {:error, :bad_digest} = Smalt.Aoq.Frame.decode_intent(flipped)
    assert {:error, :bad_length} = Smalt.Aoq.Frame.decode_page(<<0>>)
  end

  # ── anti-vacuity: mutated TTL copies must RED ───────────────────────

  @tag skip: @ontology_skip
  test "anti-vacuity: offset mutation in the graph flips the court" do
    ttl = mutate_ttl("aoq:offset 60 ; aoq:sizeBytes 4 ; aoq:wireKind \"fnv1a32\"", "aoq:offset 59 ; aoq:sizeBytes 4 ; aoq:wireKind \"fnv1a32\"")

    assert {graph, twin} = diff_pair(ttl)
    assert graph != twin, "mutated digest offset (60→59) MUST flip the court, never silent-pass"
  end

  @tag skip: @ontology_skip
  test "anti-vacuity: wireKind mutation in the graph flips the court" do
    ttl = mutate_ttl("aoq:wireKind \"reserved-zero\"", "aoq:wireKind \"u32\"")

    assert {graph, twin} = diff_pair(ttl)
    assert graph != twin, "mutated wireKind (reserved-zero→u32) MUST flip the court"
  end

  @tag skip: @ontology_skip
  test "anti-vacuity: sizeBytes mutation in the graph flips the court" do
    ttl = mutate_ttl("aoq:offset 8 ; aoq:sizeBytes 8", "aoq:offset 8 ; aoq:sizeBytes 16")

    assert {graph, twin} = diff_pair(ttl)
    assert graph != twin, "mutated key_id sizeBytes (8→16) MUST flip the court"
  end

  @tag skip: @ontology_skip
  test "anti-vacuity: version value mutation in the graph flips the court" do
    ttl = mutate_ttl(~S{aoq:value 1 ;
    aoq:nextOffset aoq:hf-epoch}, ~S{aoq:value 2 ;
    aoq:nextOffset aoq:hf-epoch})

    assert parsed_version(ttl) == {:ok, 2},
           "mutated version (1→2) MUST flip the court"
    assert parsed_version(@ontology_path |> File.read!()) == {:ok, 1}
  end

  # ── helpers ─────────────────────────────────────────────────────────

  defp diff_pair(ttl) do
    graph =
      parse_header_fields!(ttl)
      |> Enum.map(&{&1.rust_name, &1.offset, &1.size_bytes, &1.wire_kind})

    twin =
      GeneratedAoqHeaderLayout.header_fields()
      |> Enum.map(&{&1.rust_name, &1.offset, &1.size_bytes, to_string(&1.wire_kind)})

    {graph, twin}
  end

  defp mutate_ttl(old, new) do
    ttl = File.read!(@ontology_path)
    unless String.contains?(ttl, old), do: raise("anti-vacuity needle not found in TTL: #{old}")
    String.replace(ttl, old, new)
  end

  defp parsed_version(ttl) do
    case Regex.run(~r/aoq:hf-version a aoq:HeaderField ;.*?aoq:value\s+(\d+)\s*;/s, ttl) do
      [_, v] -> {:ok, String.to_integer(v)}
      nil -> :error
    end
  end

  @field_block ~r/aoq:hf-([a-z0-9-]+) a aoq:HeaderField ;(.*?)\.\n/s

  defp parse_header_fields!(ttl) do
    @field_block
    |> Regex.scan(ttl)
    |> Enum.map(fn [_, label, body] ->
      name = field_name(label)

      offset = int_of!(body, ~r/aoq:offset\s+(\d+)/)
      size = int_of!(body, ~r/aoq:sizeBytes\s+(\d+)/)
      kind = string_of!(body, ~r/aoq:wireKind\s+"([a-z0-9-]+)"/)

      %{rust_name: name, offset: offset, size_bytes: size, wire_kind: kind}
    end)
    |> Enum.sort_by(& &1.offset)
  end

  # Parses aoq:<prefix>-* HeaderField blocks (hfi = intent, hfp = page).
  defp parse_sub_header!(ttl, prefix) do
    ~r/aoq:#{prefix}-[a-z0-9-]+ a aoq:HeaderField ;(.*?)\.\n/s
    |> Regex.scan(ttl)
    |> Enum.map(fn [_, body] ->
      {string_of!(body, ~r/aoq:rustName\s+"([A-Z0-9_]+)"/), int_of!(body, ~r/aoq:offset\s+(\d+)/),
       int_of!(body, ~r/aoq:sizeBytes\s+(\d+)/), string_of!(body, ~r/aoq:wireKind\s+"([a-z0-9-]+)"/)}
    end)
    |> Enum.sort_by(&elem(&1, 1))
  end

  defp field_name(label) do
    case label do
      "magic" -> "MAGIC"
      "version" -> "VERSION"
      "epoch" -> "EPOCH"
      "key-id" -> "KEY_ID"
      "frame-ordinal" -> "FRAME_ORDINAL"
      "seq" -> "SEQ"
      "reserved" -> "RESERVED"
      "header-digest" -> "HEADER_DIGEST"
      other -> raise "unknown header field label in TTL: #{other}"
    end
  end

  defp int_of!(body, re) do
    case Regex.run(re, body) do
      [_, v] -> String.to_integer(v)
      nil -> raise "missing numeric fact (#{inspect(re.source)}) in header-field block"
    end
  end

  defp string_of!(body, re) do
    case Regex.run(re, body) do
      [_, v] -> v
      nil -> raise "missing string fact (#{inspect(re.source)}) in header-field block"
    end
  end
end
