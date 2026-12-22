defmodule Smalt.Aoq.TlsWireContract do
  @moduledoc """
  Wire-level TLS and AoQ envelope contract constants for the `0x0014`
  (`cnsa2-nss`) profile.

  Separates the TLS 1.3 record-layer cipher suite from the AoQ envelope digest
  so callers do not conflate wire-layer AEAD/HKDF (`TLS_AES_256_GCM_SHA384`)
  with application-layer envelope hashing (`SHA-512`).
  """

  @tls_wire_cipher "TLS_AES_256_GCM_SHA384"
  @envelope_digest "SHA-512"
  @initcwnd_bytes 14_600
  @cnsa2_profile_id 0x0014

  @doc """
  Returns the required TLS 1.3 wire cipher suite name.
  """
  @spec tls_wire_cipher() :: String.t()
  def tls_wire_cipher, do: @tls_wire_cipher

  @doc """
  Returns the required AoQ envelope digest algorithm name.
  """
  @spec envelope_digest() :: String.t()
  def envelope_digest, do: @envelope_digest

  @doc """
  Returns the initial congestion window size in bytes (10 * 1460 MSS).
  """
  @spec initcwnd_bytes() :: pos_integer()
  def initcwnd_bytes, do: @initcwnd_bytes

  @doc """
  Returns the CNSA 2.0 NSS profile identifier (`0x0014`).
  """
  @spec cnsa2_profile_id() :: 0x0014
  def cnsa2_profile_id, do: @cnsa2_profile_id
end
