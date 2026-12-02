defmodule Smalt.Raid.ImdsSpotSimTest do
  use ExUnit.Case, async: true

  alias Smalt.Raid.ImdsSpotSim, as: Sim

  doctest Smalt.Raid.ImdsSpotSim

  @token_path "/latest/api/token"
  @action_path "/latest/meta-data/spot/instance-action"
  @t0 1_700_000_000_000

  defp mint(state, ttl, now_ms) do
    {%{status: 200, body: tok}, state} =
      Sim.handle(state, "PUT", @token_path, [{"X-aws-ec2-metadata-token-ttl-seconds", ttl}], now_ms)

    {tok, state}
  end

  defp get_action(state, tok, now_ms) do
    Sim.handle(state, "GET", @action_path, [{"X-aws-ec2-metadata-token", tok}], now_ms)
  end

  describe "token endpoint" do
    test "PUT without ttl header is 400" do
      {r, _} = Sim.handle(Sim.new(), "PUT", @token_path, [], @t0)
      assert r.status == 400
    end

    test "ttl 0 and 21601 are 400; non-integer is 400" do
      for bad <- ["0", "21601", "abc", "-5", ""] do
        {r, _} =
          Sim.handle(Sim.new(), "PUT", @token_path, [{"x-aws-ec2-metadata-token-ttl-seconds", bad}], @t0)

        assert r.status == 400, "ttl #{inspect(bad)}"
      end
    end

    test "boundary ttls 1 and 21600 mint tokens" do
      for ttl <- ["1", "21600"] do
        {r, _} =
          Sim.handle(Sim.new(), "PUT", @token_path, [{"x-aws-ec2-metadata-token-ttl-seconds", ttl}], @t0)

        assert r.status == 200
        assert byte_size(r.body) > 0
        assert {"x-aws-ec2-metadata-token-ttl-seconds", ttl} in r.headers
      end
    end

    test "successive tokens are distinct" do
      {t1, s} = mint(Sim.new(), "60", @t0)
      {t2, _} = mint(s, "60", @t0)
      refute t1 == t2
    end

    test "wrong method on token path is 405" do
      for m <- ["GET", "POST", "DELETE"] do
        {r, _} = Sim.handle(Sim.new(), m, @token_path, [], @t0)
        assert r.status == 405
      end
    end
  end

  describe "instance-action endpoint" do
    test "GET without token is 401" do
      {r, _} = Sim.handle(Sim.new(), "GET", @action_path, [], @t0)
      assert r.status == 401
    end

    test "GET with unknown token is 401" do
      {r, _} = get_action(Sim.new(), "bogus", @t0)
      assert r.status == 401
    end

    test "with token before trigger is 404" do
      {tok, s} = mint(Sim.new(), "60", @t0)
      {r, _} = get_action(s, tok, @t0)
      assert r.status == 404
    end

    test "after trigger is 200 JSON terminate with time = now + notice" do
      {tok, s} = mint(Sim.new(), "60", @t0)
      s = Sim.trigger_interruption(s, @t0, 120_000)
      {r, _} = get_action(s, tok, @t0)
      assert r.status == 200
      assert {"content-type", "application/json"} in r.headers

      body = JSON.decode!(r.body)
      assert body["action"] == "terminate"
      assert {:ok, dt, 0} = DateTime.from_iso8601(body["time"])
      assert DateTime.to_unix(dt, :millisecond) == @t0 + 120_000
    end

    test "time follows the notice offset passed to trigger" do
      {tok, s} = mint(Sim.new(), "60", @t0)
      s = Sim.trigger_interruption(s, @t0 + 5_000, 30_000)
      {r, _} = get_action(s, tok, @t0)
      {:ok, dt, 0} = DateTime.from_iso8601(JSON.decode!(r.body)["time"])
      assert DateTime.to_unix(dt, :millisecond) == @t0 + 35_000
    end

    test "tokenless GET after trigger is still 401" do
      s = Sim.trigger_interruption(Sim.new(), @t0, 120_000)
      {r, _} = Sim.handle(s, "GET", @action_path, [], @t0)
      assert r.status == 401
    end

    test "token expiry is evaluated against the passed now_ms" do
      {tok, s} = mint(Sim.new(), "1", 0)
      s = Sim.trigger_interruption(s, 0, 1_000)
      assert {%{status: 200}, _} = get_action(s, tok, 999)
      assert {%{status: 401}, _} = get_action(s, tok, 1_000)
      assert {%{status: 401}, _} = get_action(s, tok, 5_000)
    end

    test "wrong method on action path is 405" do
      {tok, s} = mint(Sim.new(), "60", @t0)

      for m <- ["PUT", "POST", "DELETE"] do
        {r, _} = Sim.handle(s, m, @action_path, [{"X-aws-ec2-metadata-token", tok}], @t0)
        assert r.status == 405
      end
    end

    test "unknown path is 404" do
      {r, _} = Sim.handle(Sim.new(), "GET", "/latest/meta-data/nope", [], @t0)
      assert r.status == 404
    end

    test "header names are case-insensitive" do
      s = Sim.new()

      {%{status: 200, body: tok}, s} =
        Sim.handle(s, "PUT", @token_path, [{"X-AWS-EC2-METADATA-TOKEN-TTL-SECONDS", "60"}], @t0)

      s = Sim.trigger_interruption(s, @t0, 1_000)

      for name <- ["x-aws-ec2-metadata-token", "X-Aws-Ec2-Metadata-Token", "X-AWS-EC2-METADATA-TOKEN"] do
        {r, _} = Sim.handle(s, "GET", @action_path, [{name, tok}], @t0)
        assert r.status == 200, name
      end
    end

    test "method is case-insensitive" do
      {r, _} = Sim.handle(Sim.new(), "get", @action_path, [], @t0)
      assert r.status == 401
    end
  end

  describe "state" do
    test "clear_interruption returns to 404" do
      {tok, s} = mint(Sim.new(), "60", @t0)
      s = Sim.trigger_interruption(s, @t0, 1_000)
      assert {%{status: 200}, _} = get_action(s, tok, @t0)

      s = Sim.clear_interruption(s)
      assert {%{status: 404}, _} = get_action(s, tok, @t0)
    end

    test "state is immutable: original stays 404 after trigger on a copy" do
      {tok, original} = mint(Sim.new(), "60", @t0)
      triggered = Sim.trigger_interruption(original, @t0, 1_000)

      assert {%{status: 200}, _} = get_action(triggered, tok, @t0)
      assert {%{status: 404}, _} = get_action(original, tok, @t0)
    end

    test "token minted on a copy is unknown to the original state" do
      {tok, _minted} = mint(Sim.new(), "60", @t0)
      assert {%{status: 401}, _} = get_action(Sim.new(), tok, @t0)
    end

    test "invalid arguments never raise and answer 400" do
      s = Sim.new()
      assert {%{status: 400}, ^s} = Sim.handle(s, :get, @action_path, [], @t0)
      assert {%{status: 400}, ^s} = Sim.handle(s, "GET", @action_path, [], "now")
      assert Sim.trigger_interruption(s, "x", 1) == s
      assert Sim.trigger_interruption(s, 0, -1) == s
    end
  end
end
