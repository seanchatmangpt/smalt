defmodule Smalt.Powl2.Andon do
  @moduledoc """
  ANDON diagnostic receipt for a refused POWL2 rule evaluation.

  When a rule fires a refusal (e.g. "Missing Risk Officer signature for Order
  #8921"), `format_andon/4` mints a typed receipt map:

    * `rule_id` — the violated rule
    * `diagnostic` — caller-supplied message naming the exact violation
    * `agent_message` — one-line agent-consumable string carrying the rule id
      and a repair hint (an agent can read the receipt without the surrounding
      plan context and know what to fix)
    * `context_digest` — `sha256(term_to_binary(context_snapshot))`, hex — the
      same hash law as `Smalt.PPlan.ReceiptEngine.record_step/2`'s `delta_hash`
      (`ts` excluded from nothing here: the snapshot IS the bound context, so
      the digest commits to it byte-for-byte at the term level)
    * `ts` — nanosecond timestamp (injectable for replay stability)
    * `session` — session id (defaults to the current node, injectable)

  ## PROV-O N-Triples

  `ntriples/1` serializes the receipt as a `prov:Entity` that is
  `prov:wasInvalidatedBy` the refused activity (the rule evaluation that
  produced the refusal invalidates any downstream claim on the plan), with the
  context digest as an `xsd:hexBinary` `prov:value` — the same vocabulary and
  IRI conventions as `Smalt.PPlan.ReceiptEngine`'s seal serialization.

  ## PROV-O Agent chain (GAP-6a)

  Every refusal leaf names a responsible agent: a neutral, domain-blind
  `urn:smalt:agent:<session>` IRI (override with the `:agent` opt), typed
  `prov:Agent`, with `prov:wasAssociatedWith` (Activity→Agent) and
  `prov:wasAttributedTo` (Entity→Agent) edges. `verify_ntriples/1` fails
  closed on any leaf missing any chain term.
  """

  @typedoc "ANDON receipt (typed)."
  @type t :: %{
          required(:rule_id) => String.t(),
          required(:diagnostic) => String.t(),
          required(:agent_message) => String.t(),
          required(:repair_hint) => String.t(),
          required(:context_digest) => String.t(),
          required(:ts) => integer(),
          required(:session) => String.t(),
          required(:agent) => String.t(),
          required(:json_ld) => String.t()
        }

  @prov "http://www.w3.org/ns/prov#"
  @rdf_type "http://www.w3.org/1999/02/22-rdf-syntax-ns#type"
  @xsd_hex "http://www.w3.org/2001/XMLSchema#hexBinary"
  @xsd_string "http://www.w3.org/2001/XMLSchema#string"

  @doc """
  Formats an ANDON diagnostic receipt. `context_snapshot` is any term (usually
  the plan/order map at refusal time); it is bound by digest, not stored.

  Opts:

    * `:ts` — nanosecond timestamp (default `System.system_time/1`); inject a
      fixed value for replay-stable receipts
    * `:session` — session id (default current node inspect)
    * `:agent` — responsible-agent IRI (default `urn:smalt:agent:<session>`;
      a neutral, domain-blind operator/agent id from the refusal context)
    * `:repair_hint` — override the default hint derived from `rule_id`
  """
  @spec format_andon(String.t(), String.t(), term(), keyword()) :: t()
  def format_andon(rule_id, diagnostic, context_snapshot, opts \\ [])
      when is_binary(rule_id) and is_binary(diagnostic) and is_list(opts) do
    context_digest = hex(:crypto.hash(:sha256, :erlang.term_to_binary(context_snapshot)))
    ts = Keyword.get(opts, :ts, System.system_time(:nanosecond))
    session = Keyword.get(opts, :session, to_string(node()))
    agent = Keyword.get(opts, :agent, "urn:smalt:agent:#{session}")
    repair_hint = Keyword.get(opts, :repair_hint, default_repair_hint(rule_id))

    receipt = %{
      rule_id: rule_id,
      diagnostic: diagnostic,
      repair_hint: repair_hint,
      agent_message: agent_message(rule_id, diagnostic, repair_hint),
      context_digest: context_digest,
      ts: ts,
      session: session,
      agent: agent
    }

    Map.put(receipt, :json_ld, json_ld(receipt, Keyword.get(opts, :repair_action)))
  end

  @doc """
  Public repair-hint derivation by rule id (the GL-8 wire face needs the hint
  without the full receipt; same law as the receipt's default hint).
  """
  @spec repair_hint(String.t()) :: String.t()
  def repair_hint(rule_id), do: default_repair_hint(rule_id)

  @doc """
  Agent-consumable one-line diagnostic: carries the rule id and the repair
  hint so an agent reading only this string knows which rule to satisfy and
  how.
  """
  @spec agent_message(String.t(), String.t(), String.t()) :: String.t()
  def agent_message(rule_id, diagnostic, repair_hint) do
    "[ANDON #{rule_id}] #{diagnostic} — repair: #{repair_hint}"
  end

  @doc """
  GL-3 JSON-LD serialization (GRAPHLAW-SPEC §GL-3): the refusal as an
  `andon:RefusalReceipt` JSON-LD node, `@context` binding the `andon:` prefix
  over the PROV-O context, all spec-required fields present
  (@type/failedConstraint/repair action are the GL-3 falsifier's musts).

  `repair_action_override` (nil = default) pins `andon:suggestedRepairAction`.
  """
  @spec json_ld(t() | map(), String.t() | nil) :: String.t()
  def json_ld(receipt, repair_action_override \\ nil) when is_map(receipt) do
    ld = %{
      "@context" => [
        "https://www.w3.org/ns/prov.jsonld",
        %{"andon" => "https://smalt.io/ontology/andon#"}
      ],
      "@type" => "andon:RefusalReceipt",
      "andon:refusalId" => "urn:smalt:andon:#{receipt.session}:#{receipt.rule_id}:#{receipt.context_digest}",
      "andon:violatingActivity" => "urn:smalt:act:#{receipt.session}:#{receipt.rule_id}",
      "andon:failedConstraint" => receipt.rule_id,
      "andon:shapeClass" => shape_class(receipt.rule_id),
      "andon:detail" => receipt.diagnostic,
      "andon:suggestedRepairAction" => repair_action_override || "urn:smalt:action:repair_#{slug(receipt.rule_id)}",
      "prov:atTime" => iso8601(receipt.ts),
      "prov:wasInvalidatedBy" => "urn:smalt:actor:#{receipt.session}",
      "prov:wasAssociatedWith" => receipt.agent,
      "prov:wasAttributedTo" => receipt.agent,
      "andon:agent" => %{"@id" => receipt.agent, "@type" => "prov:Agent"}
    }

    Jason.encode!(ld)
  end

  @doc """
  PROV-O N-Triples serialization: the receipt is a `prov:Entity` invalidated by
  the refused activity. Digest binds the context (`prov:value` hexBinary);
  diagnostic + agent message ride as string literals so the triple block is
  self-contained. The full Activity/Entity/Agent chain is always present:
  the responsible agent is typed `prov:Agent` with `prov:wasAssociatedWith`
  (Activity→Agent) and `prov:wasAttributedTo` (Entity→Agent) edges.
  """
  @spec ntriples(t()) :: String.t()
  def ntriples(%{rule_id: rule_id, context_digest: digest, agent: agent} = receipt) do
    entity = "<urn:smalt:andon:#{receipt.session}:#{rule_id}:#{digest}>"
    activity = "<urn:smalt:act:#{receipt.session}:#{rule_id}>"
    agent_iri = "<#{agent}>"

    lines = [
      iri_line(entity, "<" <> @rdf_type <> ">", "<" <> @prov <> "Entity>"),
      iri_line(activity, "<" <> @rdf_type <> ">", "<" <> @prov <> "Activity>"),
      iri_line(agent_iri, "<" <> @rdf_type <> ">", "<" <> @prov <> "Agent>"),
      iri_line(entity, "<" <> @prov <> "wasInvalidatedBy>", activity),
      iri_line(activity, "<" <> @prov <> "wasAssociatedWith>", agent_iri),
      iri_line(entity, "<" <> @prov <> "wasAttributedTo>", agent_iri),
      lit_line(entity, "<" <> @prov <> "value>", ~s("#{digest}"^^<#{@xsd_hex}>)),
      lit_line(entity, "<" <> @prov <> "endedAtTime>",
        ~s("#{iso8601(receipt.ts)}"^^<http://www.w3.org/2001/XMLSchema#dateTime>)),
      lit_line(entity, "<" <> @prov <> "value>", ~s("#{escape(receipt.diagnostic)}"^^<#{@xsd_string}>)),
      lit_line(entity, "<" <> @prov <> "value>", ~s("#{escape(receipt.agent_message)}"^^<#{@xsd_string}>))
    ]

    Enum.join(lines, "\n")
  end

  @doc """
  Fail-closed chain verifier over an emitted N-Triples leaf: `:ok` only when
  the block carries the full Entity/Activity/Agent chain (all three type
  triples plus `wasInvalidatedBy`, `wasAssociatedWith`, `wasAttributedTo`).
  Any missing term returns `{:error, missing_terms}` — a leaf that dropped
  the Agent chain is refused downstream, never silently admitted.
  """
  @spec verify_ntriples(String.t()) :: :ok | {:error, [String.t()]}
  def verify_ntriples(nt) when is_binary(nt) do
    required = [
      ~s(<http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <http://www.w3.org/ns/prov#Entity> .),
      ~s(<http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <http://www.w3.org/ns/prov#Activity> .),
      ~s(<http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <http://www.w3.org/ns/prov#Agent> .),
      "<" <> @prov <> "wasInvalidatedBy>",
      "<" <> @prov <> "wasAssociatedWith>",
      "<" <> @prov <> "wasAttributedTo>"
    ]

    missing = Enum.reject(required, &String.contains?(nt, &1))
    if missing == [], do: :ok, else: {:error, missing}
  end

  # ---- internals ----

  # Known-rule repair hints; unknown rules get the generic re-admission hint.
  defp default_repair_hint("risk_officer_signature"),
    do: "obtain the Risk Officer signature on the plan, then resubmit"

  defp default_repair_hint("order_capacity"),
    do: "reduce the order size or split it across ticks, then resubmit"

  defp default_repair_hint(rule_id),
    do: "correct the #{rule_id} violation in the plan, then resubmit"

  defp iso8601(ns) when is_integer(ns) do
    ns
    |> DateTime.from_unix(:nanosecond)
    |> case do
      {:ok, dt} -> dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      # Out-of-range injectable ts: keep the raw integer rather than crash.
      {:error, _} -> Integer.to_string(ns)
    end
  end

  defp escape(binary), do: String.replace(binary, "\"", "\\\"")

  defp iri_line(subj, pred, obj_iri), do: subj <> " " <> pred <> " " <> obj_iri <> " ."

  defp lit_line(subj, pred, literal), do: subj <> " " <> pred <> " " <> literal <> " ."

  # shapeClass derived from LawCompiler rule ids ("Shape/class/path");
  # unknown shapes degrade to the generic class, never crash.
  defp shape_class(rule_id) do
    case String.split(rule_id, "/") do
      [_shape, class, _path] -> class
      _ -> "RuleViolation"
    
    end
  end

  defp slug(bin), do: String.replace(bin, "/", "_")

  defp hex(bin), do: Base.encode16(bin, case: :lower)
end

defmodule Smalt.Powl2.AndonWire do
  @moduledoc """
  Wire face for `Smalt.Powl2.Andon` receipts (GL-8): serializes a typed ANDON
  refusal into shapes non-BEAM agents consume.

  Two serializations, both derived from the same normalized receipt so the
  HTTP and AMQP faces can never disagree about the facts of a refusal:

  ## HTTP JSON envelope

  `http_envelope/2` returns `%{status: 422, content_type, body}` where `body`
  is:

      {"error": {"code": "GraphlawRefusal", "rule_id": "...",
                 "diagnostic": "...", "agent_message": "...",
                 "repair_hint": "...", "context_digest": "...",
                 "session": "...", "ts": 1700000000000000000}}

  Status pinion: **422 Unprocessable Content** — the request syntax is
  well-formed but the law rejected the *content* of the proposed transition.
  Distinguishable from 400 (malformed syntax), 403 (forbidden by principal),
  and 409 (conflict with peer state): the identical request becomes
  processable later by satisfying the named rule, which is exactly the
  repair-hint contract. The `{"error": {...}}` shape follows the smalt
  ARM-gateway error convention, so a plain HTTP client reads the refusal code
  without any smalt SDK.

  ## AMQP application-properties shape

  `amqp_properties/2` returns `%{body, content_type, content_encoding,
  application_properties, message_annotations, andon_ts_long}` keyed to what
  an AMQP 1.0 sender passes when publishing a refusal notification. The
  refusal code rides `application_properties["andon.code"] =
  "GraphlawRefusal"` plus flat string keys; `ts` additionally rides
  `andon_ts_long` as a binary-encoded 64-bit signed integer (AMQP long), so a
  non-BEAM consumer gets typed fields, not inspect strings. Body is
  byte-identical to the HTTP envelope body.

  ## Normalization

  `normalize/2` accepts any of the three real producers' shapes:

    * a `Smalt.Powl2.Andon` receipt (GL-3): `%{rule_id, diagnostic,
      agent_message, repair_hint, context_digest, ts, session}` — facts
      already present, passed through
    * the executor's andon tuple (GL-1): `{:powl2_andon, id, rule_id,
      diagnostic}` — the context digest is computed over the tuple itself,
      committing to the refusal identity (instance id, rule, diagnostic)
    * the executor's DETS andon receipt (GL-1): `%{shape_id, rule_id,
      diagnostic, at_ms, at_rel_ms}` — digest over `{shape, rule, diag,
      at_ms}`; `ts` from `at_ms`; `session` defaults to the current node

  Unknown shape → `{:error, :unwirable_shape}` (fail-closed: a wire face that
  silently widens its domain would emit an envelope a consumer trusts for a
  receipt it does not understand).
  """

  alias Smalt.Powl2.Andon

  @andon_code "GraphlawRefusal"
  @http_status 422
  @content_type "application/json"

  @typedoc "Canonical wire receipt (post-normalization)."
  @type wire_receipt :: %{
          required(:code) => String.t(),
          required(:rule_id) => String.t(),
          required(:diagnostic) => String.t(),
          required(:agent_message) => String.t(),
          required(:repair_hint) => String.t(),
          required(:context_digest) => String.t(),
          required(:session) => String.t(),
          required(:ts) => integer(),
          optional(:shape_id) => String.t(),
          optional(:instance_id) => String.t()
        }

  @doc """
  Normalizes any supported producer shape into the canonical wire receipt.
  Fails closed on unknown shapes (`{:error, :unwirable_shape}`).
  """
  @spec normalize(term(), keyword()) :: {:ok, wire_receipt()} | {:error, :unwirable_shape}
  def normalize(receipt, opts \\ [])

  # GL-3 `Smalt.Powl2.Andon` receipt: facts already present.
  def normalize(%{rule_id: r, diagnostic: d, context_digest: dg} = receipt, opts)
      when is_map_key(receipt, :agent_message) and is_map_key(receipt, :repair_hint) do
    {:ok,
     %{
       code: @andon_code,
       rule_id: to_string(r),
       diagnostic: to_string(d),
       agent_message: to_string(Map.fetch!(receipt, :agent_message)),
       repair_hint: to_string(Map.fetch!(receipt, :repair_hint)),
       context_digest: dg,
       session: to_string(Map.get(receipt, :session, default_session(opts))),
       ts: Map.get(receipt, :ts, System.system_time(:nanosecond))
     }}
  end

  # GL-1 executor DETS andon receipt: carries shape_id + at_ms.
  def normalize(%{shape_id: shape, rule_id: r, diagnostic: d, at_ms: at_ms}, opts)
      when is_integer(at_ms) do
    rule = to_string(r)
    diag = to_string(d)
    hint = generic_hint(rule)

    {:ok,
     %{
       code: @andon_code,
       rule_id: rule,
       diagnostic: diag,
       agent_message: Andon.agent_message(rule, diag, hint),
       repair_hint: hint,
       context_digest: sha256_hex({shape, r, d, at_ms}),
       session: default_session(opts),
       ts: at_ms,
       shape_id: to_string(shape)
     }}
  end

  # GL-1 executor andon tuple {:powl2_andon, id, rule_id, diagnostic}.
  def normalize({:powl2_andon, id, r, d}, opts) do
    rule = to_string(r)
    diag = to_string(d)
    hint = generic_hint(rule)

    {:ok,
     %{
       code: @andon_code,
       rule_id: rule,
       diagnostic: diag,
       agent_message: Andon.agent_message(rule, diag, hint),
       repair_hint: hint,
       context_digest: sha256_hex({:powl2_andon, id, r, d}),
       session: default_session(opts),
       ts: System.system_time(:nanosecond),
       instance_id: to_string(id)
     }}
  end

  def normalize(_other, _opts), do: {:error, :unwirable_shape}

  @doc """
  HTTP JSON envelope: `%{status: 422, headers, content_type, body}` (GL-CONF
  refinement, GRAPHLAW-SPEC §GL-8: the `x-ms-error-code: BusinessLawViolation`
  header face) plus the GL-3 JSON-LD refusal receipt riding the error map as
  a decode-able `json_ld` string. Fails closed on non-ANDON shapes with
  `{:error, :unwirable_shape}`.
  """
  @spec http_envelope(term(), keyword()) :: map() | {:error, :unwirable_shape}
  def http_envelope(receipt, opts \\ []) do
    case normalize(receipt, opts) do
      {:ok, wr} ->
        %{
          status: @http_status,
          headers: [{"x-ms-error-code", "BusinessLawViolation"}],
          content_type: @content_type <> "; charset=utf-8",
          body: Jason.encode!(%{"error" => error_map(wr)})
        }

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  AMQP application-properties shape: `%{body, content_type, content_encoding,
  application_properties, message_annotations, andon_ts_long}`. Body is
  byte-identical to the HTTP envelope body; `ts` is a binary AMQP long.
  """
  @spec amqp_properties(term(), keyword()) :: map() | {:error, :unwirable_shape}
  def amqp_properties(receipt, opts \\ []) do
    case normalize(receipt, opts) do
      {:ok, wr} ->
        props =
          %{
            "andon.code" => wr.code,
            "andon.rule_id" => wr.rule_id,
            "andon.diagnostic" => wr.diagnostic,
            "andon.agent_message" => wr.agent_message,
            "andon.repair_hint" => wr.repair_hint,
            "andon.context_digest" => wr.context_digest,
            "andon.session" => wr.session
          }
          |> maybe_put("andon.shape_id", Map.get(wr, :shape_id))
          |> maybe_put("andon.instance_id", Map.get(wr, :instance_id))

        %{
          body: Jason.encode!(%{"error" => error_map(wr)}),
          content_type: @content_type,
          content_encoding: "utf-8",
          application_properties: props,
          message_annotations: %{"x-opt-andon" => true},
          andon_ts_long: <<wr.ts::signed-size(64)>>
        }

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ---- internals ----

  defp error_map(wr) do
    # GAP-6a: the wire face carries the same neutral agent id the receipt
    # would default to (session-derived, domain-blind); a wire receipt that
    # already carries :agent keeps its own.
    agent = Map.get(wr, :agent) || "urn:smalt:agent:#{wr.session}"

    json_ld =
      Andon.json_ld(%{
        rule_id: wr.rule_id,
        diagnostic: wr.diagnostic,
        session: wr.session,
        ts: wr.ts,
        context_digest: wr.context_digest,
        agent: agent
      })

    %{
      "code" => wr.code,
      "rule_id" => wr.rule_id,
      "diagnostic" => wr.diagnostic,
      "agent_message" => wr.agent_message,
      "repair_hint" => wr.repair_hint,
      "context_digest" => wr.context_digest,
      "session" => wr.session,
      "ts" => wr.ts
    }
    |> maybe_put("shape_id", Map.get(wr, :shape_id))
    |> maybe_put("instance_id", Map.get(wr, :instance_id))
    |> Map.put("json_ld", json_ld)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp generic_hint(rule), do: "correct the " <> rule <> " violation in the plan, then resubmit"

  defp sha256_hex(term),
    do: Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(term)), case: :lower)

  defp default_session(opts), do: to_string(Keyword.get(opts, :session, node()))
end
