defmodule Smalt.Enclave.RtgsSettlementTest do
  # Real collaborator: dist/fmam.wasm via Smalt.Fmam.Wafer (requires the build that wires
  # the `pccf-multiparty` court into op 0x0503). A missing/stale wafer fails the suite.
  use ExUnit.Case, async: false

  alias Smalt.Enclave.RtgsSettlement, as: R
  alias Smalt.Fmam.Wafer

  @e503 0xE503

  setup_all do
    {:ok, wafer} = Wafer.start_link()
    on_exit(fn -> Wafer.stop(wafer) end)

    parties =
      for tag <- 1..3 do
        seed = Base.encode16(:binary.copy(<<tag>>, 32), case: :lower)
        {:ok, %{status: 0, payload: p}} = keygen(wafer, seed)
        %{"public_key_hex" => pk, "secret_key_hex" => sk} = Jason.decode!(p)
        %{pk: pk, sk: sk}
      end

    {:ok, wafer: wafer, parties: parties}
  end

  defp keygen(wafer, seed_hex) do
    Wafer.call(
      wafer,
      0x0503,
      Jason.encode!(%{alg: "ml-dsa-65", op: "keygen", seed_hex: seed_hex})
    )
  end

  defp sign(wafer, party, message) do
    {:ok, %{status: 0, payload: p}} =
      Wafer.call(
        wafer,
        0x0503,
        Jason.encode!(%{
          alg: "ml-dsa-65",
          op: "sign",
          secret_key_hex: party.sk,
          message_hex: Base.encode16(message, case: :lower),
          rnd_hex: Base.encode16(:binary.copy(<<7>>, 32), case: :lower)
        })
      )

    %{"signature_hex" => sig} = Jason.decode!(p)
    %{public_key_hex: party.pk, signature_hex: sig}
  end

  defp attrs(parties, overrides \\ %{}) do
    Map.merge(
      %{
        id: "rtgs-0001",
        payer: "bank-a",
        payee: "bank-b",
        amount_cents: 1_250_000,
        currency: "USD",
        threshold: 2,
        roster_pk_hex: Enum.map(parties, & &1.pk)
      },
      overrides
    )
  end

  defp proposed(ctx, overrides \\ %{}) do
    {:ok, s} = R.propose(attrs(ctx.parties, overrides), wafer: ctx.wafer)
    s
  end

  defp seals_for(ctx, s, idxs) do
    msg = R.statement(R.frame_digest(s.frame_hex))
    Enum.map(idxs, fn i -> sign(ctx.wafer, Enum.at(ctx.parties, i), msg) end)
  end

  test "propose -> quorum_sealed -> settled with receipt bound to aggregate digest", ctx do
    s = proposed(ctx)
    assert s.state == :proposed
    assert s.gas_cents == 0
    assert byte_size(Base.decode16!(s.frame_hex, case: :lower)) == 736

    {:ok, sealed} = R.seal(s, seals_for(ctx, s, [0, 2]), wafer: ctx.wafer)
    assert sealed.state == :quorum_sealed
    assert byte_size(Base.decode16!(sealed.aggregate_hex, case: :lower)) == 32

    {:ok, done} = R.settle(sealed, wafer: ctx.wafer)
    assert done.state == :settled
    assert done.receipt_hex == Base.encode16(R.receipt_digest(done, done.aggregate_hex), case: :lower)
  end

  test "aggregate and receipt are order-independent over seals", ctx do
    s = proposed(ctx)
    seals = seals_for(ctx, s, [0, 1])
    {:ok, a} = R.seal(s, seals, wafer: ctx.wafer)
    {:ok, b} = R.seal(s, Enum.reverse(seals), wafer: ctx.wafer)
    assert a.aggregate_hex == b.aggregate_hex
    {:ok, da} = R.settle(a, wafer: ctx.wafer)
    {:ok, db} = R.settle(b, wafer: ctx.wafer)
    assert da.receipt_hex == db.receipt_hex
  end

  test "different quorum or different terms change the receipt", ctx do
    s = proposed(ctx)
    {:ok, a} = R.seal(s, seals_for(ctx, s, [0, 1]), wafer: ctx.wafer)
    {:ok, b} = R.seal(s, seals_for(ctx, s, [1, 2]), wafer: ctx.wafer)
    assert a.aggregate_hex != b.aggregate_hex

    s2 = proposed(ctx, %{amount_cents: 1_250_001})
    {:ok, c} = R.seal(s2, seals_for(ctx, s2, [0, 1]), wafer: ctx.wafer)
    {:ok, da} = R.settle(a, wafer: ctx.wafer)
    {:ok, dc} = R.settle(c, wafer: ctx.wafer)
    assert da.receipt_hex != dc.receipt_hex
  end

  test "below quorum refuses 0xE503 and the settlement becomes terminal refused", ctx do
    s = proposed(ctx)

    assert {:error, {:refused, %{code: @e503, settlement: refused}}} =
             R.seal(s, seals_for(ctx, s, [0]), wafer: ctx.wafer)

    assert refused.state == :refused

    assert {:error, {:illegal_transition, :refused, :quorum_sealed}} =
             R.seal(refused, seals_for(ctx, s, [0, 1]), wafer: ctx.wafer)

    assert {:error, {:illegal_transition, :refused, :settled}} = R.settle(refused, wafer: ctx.wafer)
  end

  test "duplicate party seal refuses 0xE503", ctx do
    s = proposed(ctx)
    [one] = seals_for(ctx, s, [0])

    assert {:error, {:refused, %{code: @e503}}} =
             R.seal(s, [one, one], wafer: ctx.wafer)
  end

  test "signature over a different frame refuses 0xE503", ctx do
    s = proposed(ctx)
    other = proposed(ctx, %{id: "rtgs-0002"})
    seals = seals_for(ctx, s, [0]) ++ seals_for(ctx, other, [1])

    assert {:error, {:refused, %{code: @e503}}} = R.seal(s, seals, wafer: ctx.wafer)
  end

  test "1-bit flip in a seal signature refuses 0xE503", ctx do
    s = proposed(ctx)
    [a, b] = seals_for(ctx, s, [0, 1])
    <<first, rest::binary>> = Base.decode16!(b.signature_hex, case: :lower)
    flipped = Base.encode16(<<Bitwise.bxor(first, 1), rest::binary>>, case: :lower)

    assert {:error, {:refused, %{code: @e503}}} =
             R.seal(s, [a, %{b | signature_hex: flipped}], wafer: ctx.wafer)
  end

  test "terms mutated after sealing refuse at settle", ctx do
    s = proposed(ctx)
    {:ok, sealed} = R.seal(s, seals_for(ctx, s, [0, 1]), wafer: ctx.wafer)
    tampered = %{sealed | amount_cents: sealed.amount_cents + 1}

    assert {:error, {:refused, %{reason: :terms_not_bound_to_frame, code: @e503, settlement: r}}} =
             R.settle(tampered, wafer: ctx.wafer)

    assert r.state == :refused
  end

  test "non-zero gas refuses at settle", ctx do
    s = proposed(ctx)
    {:ok, sealed} = R.seal(s, seals_for(ctx, s, [0, 1]), wafer: ctx.wafer)

    assert {:error, {:refused, %{reason: :gas_not_zero}}} =
             R.settle(%{sealed | gas_cents: 1}, wafer: ctx.wafer)
  end

  test "illegal transitions leave state untouched", ctx do
    s = proposed(ctx)
    assert {:error, {:illegal_transition, :proposed, :settled}} = R.settle(s, wafer: ctx.wafer)

    {:ok, sealed} = R.seal(s, seals_for(ctx, s, [0, 1]), wafer: ctx.wafer)

    assert {:error, {:illegal_transition, :quorum_sealed, :quorum_sealed}} =
             R.seal(sealed, seals_for(ctx, s, [0, 1]), wafer: ctx.wafer)

    {:ok, done} = R.settle(sealed, wafer: ctx.wafer)

    assert {:error, {:illegal_transition, :settled, :settled}} = R.settle(done, wafer: ctx.wafer)
  end

  test "propose refuses malformed attrs with local typed refusals", ctx do
    for {over, reason} <- [
          {%{amount_cents: 0}, :amount_not_positive_integer_cents},
          {%{amount_cents: 12.5}, :amount_not_positive_integer_cents},
          {%{payee: "bank-a"}, :self_settlement},
          {%{threshold: 0}, :bad_threshold},
          {%{threshold: 4}, :bad_threshold},
          {%{roster_pk_hex: []}, :bad_roster}
        ] do
      assert {:error, {:refused, %{reason: ^reason, code: nil}}} =
               R.propose(attrs(ctx.parties, over), wafer: ctx.wafer)
    end
  end

  test "module source opens no network surface" do
    src = File.read!(Path.expand("../../../lib/smalt/enclave/rtgs_settlement.ex", __DIR__))

    for banned <- [":gen_tcp", ":gen_udp", ":httpc", ":ssl", "Req.", "Finch", "HTTPoison", "Process.sleep"] do
      refute String.contains?(src, banned), "network/sleep token #{banned} present"
    end
  end
end
