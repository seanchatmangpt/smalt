defmodule Smalt.FFB.MsOfficialSdkCourtTest do
  use ExUnit.Case, async: false

  alias Smalt.FFB.MsHttpServer

  @python Path.expand("../../../smalt-cli/.venv-cli/bin/python", __DIR__)
  @node_blob_court Path.expand("ms_azure_blob_sdk_court.mjs", __DIR__)
  @node_graph_court Path.expand("ms_graph_sdk_court.mjs", __DIR__)

  setup do
    unless File.exists?(@python) do
      raise "Missing python SDK venv at #{@python}"
    end

    :ok
  end

  test "official azure-storage-blob 12.31.0 SDK end-to-end court (CRUD, stage_block/commit_block_list, prefix/paged list, HEAD, ranged/empty download, < 50 ms, 0 B egress)" do
    {:ok, pid, port} = MsHttpServer.start_link(raid_root: nil)
    on_exit(fn -> MsHttpServer.stop(pid) end)

    py = """
    import base64, socket, time
    from azure.core.exceptions import ResourceExistsError, ResourceNotFoundError
    from azure.storage.blob import BlobServiceClient, ContentSettings

    # --- 0 B External Egress Socket Guard ---
    ALLOWED_HOSTS = {"127.0.0.1", "::1", "localhost"}
    _orig_getaddrinfo = socket.getaddrinfo
    _orig_create_conn = socket.create_connection
    _orig_connect = socket.socket.connect

    def _guard_host(host):
        if host not in ALLOWED_HOSTS:
            raise RuntimeError(f"EXTERNAL_EGRESS_BLOCKED: {host}")

    def _guarded_getaddrinfo(host, *args, **kwargs):
        _guard_host(host)
        return _orig_getaddrinfo(host, *args, **kwargs)

    def _guarded_create_conn(address, *args, **kwargs):
        _guard_host(address[0])
        return _orig_create_conn(address, *args, **kwargs)

    def _guarded_connect(self, address):
        if isinstance(address, tuple) and len(address) >= 1:
            _guard_host(address[0])
        return _orig_connect(self, address)

    socket.getaddrinfo = _guarded_getaddrinfo
    socket.create_connection = _guarded_create_conn
    socket.socket.connect = _guarded_connect

    def timed(label, fn):
        t0 = time.perf_counter()
        res = fn()
        ms = (time.perf_counter() - t0) * 1000.0
        assert ms < 50.0, f"{label} exceeded 50 ms: {ms:.2f} ms"
        return res

    cred = {
        "account_name": "devstoreaccount1",
        "account_key": "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==",
    }
    service = BlobServiceClient(account_url="http://127.0.0.1:#{port}", credential=cred)
    container = service.get_container_client("sdk-court")

    # Warm-up 1 call
    service.get_service_properties()

    # 1. Create container + properties + metadata + adversarial duplicate refusal (409)
    timed("create_container", lambda: container.create_container())
    timed("set_container_metadata", lambda: container.set_container_metadata({"env": "local"}))
    cprops = timed("get_container_properties", lambda: container.get_container_properties())
    assert cprops.metadata.get("env") == "local"

    try:
        container.create_container()
        raise AssertionError("Expected ResourceExistsError on duplicate create_container")
    except ResourceExistsError:
        pass

    # 2. Upload blobs with distinct prefixes + 0-byte blob + overwrite=False refusal
    payload_a = b"alpha-sovereign-payload-" + bytes(range(32))
    payload_b = b"beta-payload-xyz"

    blob_a = container.get_blob_client("alpha/one.bin")
    timed("upload_blob_a", lambda: blob_a.upload_blob(
        payload_a,
        overwrite=False,
        validate_content=True,
        content_settings=ContentSettings(content_type="application/octet-stream"),
    ))

    try:
        blob_a.upload_blob(b"overwrite-attempt", overwrite=False)
        raise AssertionError("Expected ResourceExistsError on overwrite=False")
    except ResourceExistsError:
        pass

    blob_b = container.get_blob_client("beta/two.bin")
    timed("upload_blob_b", lambda: blob_b.upload_blob(payload_b, overwrite=True, validate_content=True))

    blob_empty = container.get_blob_client("empty/zero.bin")
    timed("upload_blob_empty", lambda: blob_empty.upload_blob(b"", overwrite=True))

    # 2b. stage_block + commit_block_list + get_block_list
    blk_blob = container.get_blob_client("staged/blocks.bin")
    b1 = base64.b64encode(b"b1").decode("ascii")
    b2 = base64.b64encode(b"b2").decode("ascii")
    timed("stage_block_1", lambda: blk_blob.stage_block(b1, b"hello-"))
    timed("stage_block_2", lambda: blk_blob.stage_block(b2, b"blocks"))
    timed("commit_block_list", lambda: blk_blob.commit_block_list([b1, b2]))
    committed, _uncommitted = timed("get_block_list", lambda: blk_blob.get_block_list("committed"))
    assert len(committed) == 2
    assert timed("download_staged", lambda: blk_blob.download_blob().readall()) == b"hello-blocks"
    timed("delete_staged", lambda: blk_blob.delete_blob())

    # 3. Prefix filtering via restype=container&comp=list&prefix=alpha/
    alpha_names = timed("list_alpha", lambda: [b.name for b in container.list_blobs(name_starts_with="alpha/")])
    assert alpha_names == ["alpha/one.bin"], f"Unexpected prefix list: {alpha_names}"

    # Multi-page listing with results_per_page=1 verifying marker/maxresults/NextMarker
    all_names = timed("list_paged", lambda: [b.name for b in container.list_blobs(results_per_page=1)])
    assert all_names == ["alpha/one.bin", "beta/two.bin", "empty/zero.bin"], f"Unexpected paged list: {all_names}"

    # 4. get_blob_properties() (HEAD) must preserve Content-Length on wire
    props = timed("get_blob_properties", lambda: blob_a.get_blob_properties())
    assert props.size == len(payload_a), f"HEAD size mismatch: {props.size} != {len(payload_a)}"
    assert props.etag and props.content_settings.content_md5

    # 5. download_blob().readall() exact round-trip
    downloaded_a = timed("download_blob_a", lambda: blob_a.download_blob(validate_content=True).readall())
    assert downloaded_a == payload_a, "Downloaded bytes mismatch for alpha/one.bin"

    downloaded_empty = timed("download_empty", lambda: blob_empty.download_blob().readall())
    assert downloaded_empty == b"", f"Expected empty bytes, got {downloaded_empty!r}"

    # 6. delete_blob() + adversarial ResourceNotFoundError refusal (404 BlobNotFound)
    timed("delete_blob_a", lambda: blob_a.delete_blob())
    try:
        blob_a.download_blob().readall()
        raise AssertionError("Expected ResourceNotFoundError after delete_blob")
    except ResourceNotFoundError:
        pass

    try:
        container.get_blob_client("does/not/exist.bin").get_blob_properties()
        raise AssertionError("Expected ResourceNotFoundError on missing blob HEAD")
    except ResourceNotFoundError:
        pass

    # 7. delete_container() + adversarial ResourceNotFoundError refusal
    timed("delete_container", lambda: container.delete_container())
    try:
        container.delete_container()
        raise AssertionError("Expected ResourceNotFoundError on second delete_container")
    except ResourceNotFoundError:
        pass

    print("AZURE_STORAGE_BLOB_12_31_0_COURT_OK")
    """

    {out, status} = System.cmd(@python, ["-c", py], stderr_to_stdout: true)
    assert status == 0, "Official azure-storage-blob SDK court failed (#{status}):\n#{out}"
    assert out =~ "AZURE_STORAGE_BLOB_12_31_0_COURT_OK"
  end

  test "official Node @azure/storage-blob offline court (path-style & root-style, blocklist, conditional 412, < 50 ms, 0 B egress)" do
    {:ok, pid, port} = MsHttpServer.start_link(raid_root: nil)
    on_exit(fn -> MsHttpServer.stop(pid) end)

    {out, status} =
      System.cmd("node", [@node_blob_court, to_string(port)], stderr_to_stdout: true)

    if status == 3 and out =~ "[MISSING-PKG]" do
      # R7 honesty: report missing external package clearly without fabricating a pass
      flunk("R7 [MISSING-PKG]: #{out}")
    end

    assert status == 0, "Node @azure/storage-blob court failed (#{status}):\n#{out}"
    assert out =~ "NODE_AZURE_STORAGE_BLOB_COURT_OK"
    assert out =~ "egress_bytes=0"
  end

  test "offline msgraph loopback court + R7 package availability diagnostic (< 50 ms, 0 B egress)" do
    {:ok, pid, port} = MsHttpServer.start_link(raid_root: nil)
    on_exit(fn -> MsHttpServer.stop(pid) end)

    # Check Python msgraph-sdk availability honestly per R7
    {py_out, py_status} =
      System.cmd(@python, ["-c", "import msgraph; print('PY_MSGRAPH_PRESENT')"],
        stderr_to_stdout: true
      )

    if py_status != 0 do
      IO.puts(
        "[MISSING-PKG] python msgraph-sdk not installed in #{@python}: #{String.trim(py_out)}"
      )
    end

    {out, status} =
      System.cmd("node", [@node_graph_court, to_string(port)], stderr_to_stdout: true)

    assert status == 0, "Offline msgraph loopback court failed (#{status}):\n#{out}"
    assert out =~ "MSGRAPH_LOOPBACK_COURT_OK"
    assert out =~ "egress_bytes=0"
  end

  test "raid_root persists blobs across MsHttpServer stop and restart for azure-storage-blob SDK" do
    tmp_dir = Path.join(System.tmp_dir!(), "smalt_ms_court_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf!(tmp_dir) end)

    {:ok, pid1, port1} = MsHttpServer.start_link(raid_root: tmp_dir)

    py_put = """
    from azure.storage.blob import BlobServiceClient
    client = BlobServiceClient(account_url="http://127.0.0.1:#{port1}")
    c = client.get_container_client("durable")
    c.create_container()
    c.get_blob_client("state/receipt.bin").upload_blob(b"raid-durable-bytes")
    print("PUT_OK")
    """

    {out1, status1} = System.cmd(@python, ["-c", py_put], stderr_to_stdout: true)
    assert status1 == 0, "SDK put failed: #{out1}"
    assert out1 =~ "PUT_OK"

    :ok = MsHttpServer.stop(pid1)

    {:ok, pid2, port2} = MsHttpServer.start_link(raid_root: tmp_dir)
    on_exit(fn -> MsHttpServer.stop(pid2) end)

    py_get = """
    from azure.storage.blob import BlobServiceClient
    client = BlobServiceClient(account_url="http://127.0.0.1:#{port2}")
    c = client.get_container_client("durable")
    names = [b.name for b in c.list_blobs(name_starts_with="state/")]
    assert names == ["state/receipt.bin"], names
    data = c.get_blob_client("state/receipt.bin").download_blob().readall()
    assert data == b"raid-durable-bytes", data
    print("RESTART_GET_OK")
    """

    {out2, status2} = System.cmd(@python, ["-c", py_get], stderr_to_stdout: true)
    assert status2 == 0, "SDK get after restart failed: #{out2}"
    assert out2 =~ "RESTART_GET_OK"
  end
end
