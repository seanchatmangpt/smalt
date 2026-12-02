Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.Burn4cWireAuthTest do
  # async: false -- mutates the process-global SMALT_RAID_BACKEND env var.
  use ExUnit.Case, async: false

  alias Smalt.Raid.{SovereignRaid, WireAuth, WireHttp, WireHttpBackend}
  alias Smalt.Raid.Test.{Fleet, WireServer}

  setup do
    root = Fleet.tmp_root("auth")
    fleet = Fleet.start(root)
    vars =
      ["SMALT_RAID_BACKEND"] ++
        for c <- ~w(AWS AZURE GCP OCI), s <- ~w(ENDPOINT ACCESS_KEY SECRET_KEY REGION), do: "SMALT_RAID_#{c}_#{s}"

    prior = Map.new(vars, &{&1, System.get_env(&1)})

    on_exit(fn ->
      for {k, v} <- prior, do: if(v, do: System.put_env(k, v), else: System.delete_env(k))
      Fleet.stop_all(fleet)
      File.rm_rf(root)
    end)

    Enum.each(vars, &System.delete_env/1)
    %{fleet: fleet}
  end

  test "authenticated shard round trip on all four clouds", %{fleet: fleet} do
    {:ok, st} = WireHttpBackend.init(endpoints: fleet.endpoints)

    for cloud <- Fleet.clouds() do
      bin = :crypto.strong_rand_bytes(300)
      assert {:ok, ^st} = WireHttpBackend.put_shard(st, "k1", cloud, bin)
      assert {:ok, ^bin} = WireHttpBackend.get_shard(st, "k1", cloud)
      assert :error = WireHttpBackend.get_shard(st, "absent", cloud)
    end
  end

  test "missing Authorization header is 401 on every cloud", %{fleet: fleet} do
    for cloud <- Fleet.clouds() do
      url = WireServer.url(fleet.servers[cloud]) <> "/smalt-raid/raid/x/y"
      sha = WireAuth.sha256_hex("x")
      assert {:ok, %{status: 401}} = WireHttp.request("PUT", url, [{"x-content-sha256", sha}], "x")
      assert {:ok, %{status: 401}} = WireHttp.request("GET", url, [], <<>>)
    end
  end

  test "dev key and wrong secret are 403 on every cloud", %{fleet: fleet} do
    for cloud <- Fleet.clouds() do
      dev = %{fleet.endpoints[cloud] | access_key: "dev", secret: "dev"}
      {:ok, st} = WireHttpBackend.init(endpoints: %{fleet.endpoints | cloud => dev})
      assert {:error, {:http, 403}} = WireHttpBackend.put_shard(st, "k", cloud, "payload")

      bad = %{fleet.endpoints[cloud] | secret: Base.encode64("not-the-secret")}
      {:ok, st2} = WireHttpBackend.init(endpoints: %{fleet.endpoints | cloud => bad})
      assert {:error, {:http, 403}} = WireHttpBackend.put_shard(st2, "k", cloud, "payload")
    end
  end

  test "413 for a declared body over 128 MiB", %{fleet: fleet} do
    for cloud <- Fleet.clouds() do
      srv = fleet.servers[cloud]
      ep = fleet.endpoints[cloud]
      len = WireServer.max_body() + 1
      path = "/smalt-raid/raid/huge/#{cloud}.shard"

      req = %{
        method: "PUT",
        host: WireHttp.authority(ep.url),
        path: path,
        content_sha256: WireAuth.sha256_hex("huge"),
        content_length: len,
        date: WireAuth.stamp()
      }

      lines =
        for {k, v} <- WireAuth.sign(cloud, ep, req) ++ [{"host", req.host}, {"content-length", "#{len}"}],
            do: "#{k}: #{v}\r\n"

      {:ok, sock} = :gen_tcp.connect({127, 0, 0, 1}, srv.port, [:binary, active: false], 2_000)
      :ok = :gen_tcp.send(sock, ["PUT #{path} HTTP/1.1\r\n", lines, "\r\n"])
      assert {:ok, resp} = :gen_tcp.recv(sock, 0, 5_000)
      assert String.starts_with?(resp, "HTTP/1.1 413")
      :gen_tcp.close(sock)
    end
  end

  test "init refuses to start when any cloud lacks credentials (fail closed)", %{fleet: fleet} do
    for cloud <- Fleet.clouds() do
      no_secret = %{fleet.endpoints[cloud] | secret: ""}

      assert {:error, {:refused, 0xE502, {:missing_credentials, ^cloud}}} =
               WireHttpBackend.init(endpoints: %{fleet.endpoints | cloud => no_secret})

      no_key = %{fleet.endpoints[cloud] | access_key: nil}

      assert {:error, {:refused, 0xE502, {:missing_credentials, ^cloud}}} =
               WireHttpBackend.init(endpoints: %{fleet.endpoints | cloud => no_key})
    end
  end

  test "SMALT_RAID_BACKEND=wire_http_4cloud refuses the in-memory map, roots and foreign backends",
       %{fleet: fleet} do
    System.put_env("SMALT_RAID_BACKEND", "wire_http_4cloud")
    Process.flag(:trap_exit, true)

    refusals = [
      [],
      [root: nil],
      [root: Fleet.tmp_root("refused_root")],
      [backend: Smalt.Raid.L14MemoryBackend],
      [backend: Smalt.Raid.L14FileBackend, backend_opts: [root: Fleet.tmp_root("refused_file")]]
    ]

    for opts <- refusals do
      assert {:error, {:backend_init_failed, {:refused, code, _}}} = SovereignRaid.start_link(opts)
      assert code in [0xE501, 0xE502]
    end

    assert {:error, {:refused, 0xE501, :memory_backend_under_wire_http_4cloud}} =
             Smalt.Raid.L14MemoryBackend.init([])

    # Wire backend with endpoints works end-to-end through the XOR 3+1 store.
    pid = start_supervised!({SovereignRaid, [backend_opts: [endpoints: fleet.endpoints]]})
    payload = :crypto.strong_rand_bytes(4_099)
    assert {:ok, _} = SovereignRaid.put(pid, "wire-key", payload)
    assert {:ok, ^payload} = SovereignRaid.get(pid, "wire-key")

    # Real blackout of one cloud: the get still reconstructs.
    Fleet.stop_cloud(fleet, :azure)
    assert {:ok, ^payload} = SovereignRaid.get(pid, "wire-key")
  end

  test "aws and gcp signing share SigV4 primitives; verify round-trips and rejects tamper" do
    creds = %{access_key: "AKID", secret: "sekret", region: nil}
    sha = WireAuth.sha256_hex("body")
    assert sha == Smalt.AWS.SigV4.sha256_hex("body")

    req = %{
      method: "PUT",
      host: "127.0.0.1:1",
      path: "/smalt-raid/raid/a/b",
      content_sha256: sha,
      content_length: 4,
      date: "20260101T000000Z"
    }

    for cloud <- [:aws, :gcp] do
      headers = Map.new(WireAuth.sign(cloud, creds, req))
      lookup = fn "AKID" -> {:ok, "sekret"}; _ -> :error end
      assert :ok = WireAuth.verify(cloud, lookup, req, headers)
      assert {:error, 403} = WireAuth.verify(cloud, lookup, %{req | path: "/other"}, headers)
      assert {:error, 403} = WireAuth.verify(cloud, fn _ -> {:ok, "wrong"} end, req, headers)
    end

    aws_auth = WireAuth.sign(:aws, creds, req) |> Map.new() |> Map.fetch!("authorization")
    assert {:ok, %{akid: "AKID", region: "us-east-1", service: "s3"}} =
             Smalt.AWS.SigV4.parse_auth(aws_auth)
  end

  test "unknown selector value is refused" do
    System.put_env("SMALT_RAID_BACKEND", "carrier_pigeon")
    Process.flag(:trap_exit, true)

    assert {:error, {:backend_init_failed, {:refused, 0xE501, {:unknown_backend_selector, "carrier_pigeon"}}}} =
             SovereignRaid.start_link([])
  end
end
