defmodule Smalt.Aoq.InitcwndBudget do
  @moduledoc """
  Deterministic `initcwnd=10` flight-size budget model for the AoQ `0x0014`
  (`cnsa2-nss`) cold handshake.

  Models RFC 6928 `initcwnd=10` (`10 * 1,460 B = 14,600 B`) against the
  `ML-KEM-1024` + `ML-DSA-87` cold flight:

    * `ML-KEM-1024` ciphertext: `1,568 B`
    * `ML-DSA-87` public key: `2,592 B`
    * `ML-DSA-87` signature: `4,627 B`
    * Leaf-only cold flight: `1,568 + 2,592 + 4,627 + 4,627 = 13,414 B`
      (`1,186 B` headroom inside `initcwnd=10`, `1 RTT`)
    * With 1 CA certificate: `13,414 + (2,592 + 4,627) = 20,633 B`
      (`6,033 B` overflow beyond `initcwnd=10`, `2 RTT` under slow-start doubling)
  """

  @initcwnd_segments 10
  @mss_bytes 1_460
  @initcwnd_budget_bytes @initcwnd_segments * @mss_bytes

  @ml_kem_1024_ct_bytes 1_568
  @ml_dsa_87_pk_bytes 2_592
  @ml_dsa_87_sig_bytes 4_627
  @ml_dsa_87_cert_bytes @ml_dsa_87_pk_bytes + @ml_dsa_87_sig_bytes

  @leaf_only_cold_flight_bytes @ml_kem_1024_ct_bytes + @ml_dsa_87_cert_bytes +
                                 @ml_dsa_87_sig_bytes
  @one_ca_cold_flight_bytes @leaf_only_cold_flight_bytes + @ml_dsa_87_cert_bytes

  @profile_cnsa2_nss 0x0014

  @typedoc "Evaluation report comparing a cold flight against an initial congestion window budget."
  @type report :: %{
          profile: non_neg_integer(),
          ca_count: non_neg_integer(),
          initcwnd_segments: pos_integer(),
          mss_bytes: pos_integer(),
          budget_bytes: pos_integer(),
          flight_bytes: non_neg_integer(),
          headroom_bytes: integer(),
          overflow_bytes: non_neg_integer(),
          fits_in_initcwnd?: boolean(),
          rtts_required: pos_integer(),
          status: :ok | :exceeds_initcwnd
        }

  @spec initcwnd_segments() :: pos_integer()
  def initcwnd_segments, do: @initcwnd_segments

  @spec mss_bytes() :: pos_integer()
  def mss_bytes, do: @mss_bytes

  @spec initcwnd_budget_bytes() :: pos_integer()
  def initcwnd_budget_bytes, do: @initcwnd_budget_bytes

  @spec ml_kem_1024_ct_bytes() :: pos_integer()
  def ml_kem_1024_ct_bytes, do: @ml_kem_1024_ct_bytes

  @spec ml_dsa_87_pk_bytes() :: pos_integer()
  def ml_dsa_87_pk_bytes, do: @ml_dsa_87_pk_bytes

  @spec ml_dsa_87_sig_bytes() :: pos_integer()
  def ml_dsa_87_sig_bytes, do: @ml_dsa_87_sig_bytes

  @spec ml_dsa_87_cert_bytes() :: pos_integer()
  def ml_dsa_87_cert_bytes, do: @ml_dsa_87_cert_bytes

  @spec leaf_only_cold_flight_bytes() :: pos_integer()
  def leaf_only_cold_flight_bytes, do: @leaf_only_cold_flight_bytes

  @spec one_ca_cold_flight_bytes() :: pos_integer()
  def one_ca_cold_flight_bytes, do: @one_ca_cold_flight_bytes

  @doc """
  Computes the cold flight size in bytes for the given number of CA certificates
  above the leaf certificate (`0` = leaf-only `13,414 B`, `1` = `20,633 B`).
  """
  @spec cold_flight_bytes(non_neg_integer()) :: pos_integer()
  def cold_flight_bytes(ca_count \\ 0) when is_integer(ca_count) and ca_count >= 0 do
    @leaf_only_cold_flight_bytes + ca_count * @ml_dsa_87_cert_bytes
  end

  @doc """
  Computes the minimum number of RTTs required to deliver `flight_bytes` starting
  from `initial_window_bytes` under standard slow-start doubling (`w -> 2w`).
  """
  @spec rtts_required(non_neg_integer(), pos_integer()) :: pos_integer()
  def rtts_required(flight_bytes, initial_window_bytes \\ @initcwnd_budget_bytes)
      when is_integer(flight_bytes) and flight_bytes >= 0 and
             is_integer(initial_window_bytes) and initial_window_bytes > 0 do
    do_rtts_required(flight_bytes, initial_window_bytes, 1)
  end

  defp do_rtts_required(remaining, window, rtts) when remaining <= window, do: rtts

  defp do_rtts_required(remaining, window, rtts) do
    do_rtts_required(remaining - window, window * 2, rtts + 1)
  end

  @doc """
  Evaluates a cold flight against `initcwnd=10` (or custom `:initcwnd_segments` /
  `:mss_bytes` / `:extra_bytes` options).
  """
  @spec evaluate(keyword()) :: report()
  def evaluate(opts \\ []) when is_list(opts) do
    ca_count = Keyword.get(opts, :ca_count, 0)
    initcwnd_segments = Keyword.get(opts, :initcwnd_segments, @initcwnd_segments)
    mss_bytes = Keyword.get(opts, :mss_bytes, @mss_bytes)
    extra_bytes = Keyword.get(opts, :extra_bytes, 0)

    if not (is_integer(ca_count) and ca_count >= 0) do
      raise ArgumentError, "ca_count must be a non-negative integer"
    end

    if not (is_integer(initcwnd_segments) and initcwnd_segments > 0) do
      raise ArgumentError, "initcwnd_segments must be a positive integer"
    end

    if not (is_integer(mss_bytes) and mss_bytes > 0) do
      raise ArgumentError, "mss_bytes must be a positive integer"
    end

    if not (is_integer(extra_bytes) and extra_bytes >= 0) do
      raise ArgumentError, "extra_bytes must be a non-negative integer"
    end

    budget_bytes = initcwnd_segments * mss_bytes
    flight_bytes = cold_flight_bytes(ca_count) + extra_bytes
    headroom_bytes = budget_bytes - flight_bytes
    fits? = headroom_bytes >= 0

    %{
      profile: @profile_cnsa2_nss,
      ca_count: ca_count,
      initcwnd_segments: initcwnd_segments,
      mss_bytes: mss_bytes,
      budget_bytes: budget_bytes,
      flight_bytes: flight_bytes,
      headroom_bytes: headroom_bytes,
      overflow_bytes: if(fits?, do: 0, else: -headroom_bytes),
      fits_in_initcwnd?: fits?,
      rtts_required: rtts_required(flight_bytes, budget_bytes),
      status: if(fits?, do: :ok, else: :exceeds_initcwnd)
    }
  end

  @doc """
  Fail-closed check returning `{:ok, report}` if the cold flight fits inside
  the initial congestion window, or `{:error, :initcwnd_overflow, report}` otherwise.
  """
  @spec check(keyword()) :: {:ok, report()} | {:error, :initcwnd_overflow, report()}
  def check(opts \\ []) when is_list(opts) do
    report = evaluate(opts)

    if report.fits_in_initcwnd? do
      {:ok, report}
    else
      {:error, :initcwnd_overflow, report}
    end
  end
end
