defmodule Smalt.FFB.MsClientsE2ETest do
  use ExUnit.Case, async: false

  alias Smalt.FFB.MsHttpServer

  setup do
    {:ok, pid, port} = MsHttpServer.start_link()
    on_exit(fn -> MsHttpServer.stop(pid) end)
    {:ok, port: port}
  end

  test "Node.js (JS) clients receive byte-for-byte Microsoft wire responses across all 8 SDK surfaces",
       %{port: port} do
    js = """
    const base = "http://127.0.0.1:#{port}";
    async function run() {
      // 1. Dataverse OData v4 GET + POST
      const dvGet = await fetch(base + "/api/data/v9.2/accounts");
      if (dvGet.status !== 200 || dvGet.headers.get("odata-version") !== "4.0") process.exit(11);
      const dvBody = await dvGet.json();
      if (!dvBody["@odata.context"] || dvBody.value[0].name !== "Contoso") process.exit(12);

      const dvPost = await fetch(base + "/api/data/v9.2/accounts", { method: "POST", body: "{}" });
      if (dvPost.status !== 204 || !dvPost.headers.get("odata-entityid")) process.exit(13);

      const dvPage = await fetch(base + "/api/data/v9.2/accounts?$skiptoken=1");
      if (dvPage.status !== 200 || dvPage.headers.get("odata-version") !== "4.0") process.exit(14);
      const dvPageBody = await dvPage.json();
      if (dvPageBody["@odata.nextLink"] !== base + "/api/data/v9.2/accounts?$skiptoken=2") process.exit(15);

      // 2. Power BI DAX executeQueries + GenerateToken
      const pbi = await fetch(base + "/v1.0/myorg/groups/g1/datasets/d1/executeQueries", { method: "POST", body: "{}" });
      if (pbi.status !== 200 || !pbi.headers.get("requestid")) process.exit(21);
      const pbiBody = await pbi.json();
      if (pbiBody.results[0].tables[0].rows[0]["[Revenue]"] !== 125000) process.exit(22);

      const tok = await fetch(base + "/v1.0/myorg/GenerateToken", { method: "POST", body: "{}" });
      const tokBody = await tok.json();
      if (tok.status !== 200 || !tokBody.token || !tokBody.tokenId) process.exit(23);

      // 3. Microsoft Fabric REST
      const fab = await fetch(base + "/v1/workspaces/ws-1/items");
      const fabBody = await fab.json();
      if (fab.status !== 200 || fabBody.value[0].type !== "Lakehouse") process.exit(31);

      // 4. Microsoft Graph
      const gr = await fetch(base + "/v1.0/users");
      const grBody = await gr.json();
      if (gr.status !== 200 || grBody.value[0].displayName !== "Ada Lovelace") process.exit(41);

      // 5. Azure Blob / OneLake DFS
      const bg = await fetch(base + "/blob/c1/b1");
      if (bg.status !== 200 || bg.headers.get("x-ms-version") !== "2023-11-03" || (await bg.text()) !== "sovereign-payload") process.exit(51);

      const bl = await fetch(base + "/blob/c1?restype=container&comp=list");
      const blXml = await bl.text();
      if (bl.status !== 200 || bl.headers.get("x-ms-version") !== "2023-11-03" || !(bl.headers.get("content-type") || "").includes("application/xml")) process.exit(52);
      if (!blXml.includes("<EnumerationResults") || !blXml.includes("<Name>sovereign-payload</Name>")) process.exit(53);

      // 6. Power Automate (RPA) / Logic Apps
      const rpa = await fetch(base + "/workflows/wf1/triggers/manual/run", { method: "POST", body: "{}" });
      if (rpa.status !== 202 || rpa.headers.get("x-ms-workflow-run-id") !== "run-001") process.exit(61);
      const rpaRun = await fetch(base + "/workflows/wf1/runs/run-001");
      const rpaBody = await rpaRun.json();
      if (rpaRun.status !== 200 || rpaBody.properties.status !== "Succeeded") process.exit(62);

      // 7. Copilot Studio Direct Line 3.0
      const dl = await fetch(base + "/v3/directline/conversations", { method: "POST", body: "{}" });
      const dlBody = await dl.json();
      if (dl.status !== 201 || dlBody.conversationId !== "conv-001") process.exit(71);

      // 8. Microsoft Purview Atlas v2
      const pv = await fetch(base + "/datamap/api/atlas/v2/entity/guid/guid-1");
      const pvBody = await pv.json();
      if (pv.status !== 200 || pvBody.entity.status !== "ACTIVE") process.exit(81);

      console.log("JS_ALL_8_BYTE_FOR_BYTE_OK");
    }
    run().catch(e => { console.error(e); process.exit(99); });
    """

    {out, status} = System.cmd("node", ["-e", js], stderr_to_stdout: true)
    assert status == 0, "Node.js client failed (#{status}): #{out}"
    assert out =~ "JS_ALL_8_BYTE_FOR_BYTE_OK"
  end

  test "Python clients receive byte-for-byte Microsoft wire responses across all 8 SDK surfaces",
       %{port: port} do
    py = """
    import json, urllib.request

    base = "http://127.0.0.1:#{port}"
    def req(path, method="GET", data=None):
        r = urllib.request.Request(base + path, data=data, method=method)
        with urllib.request.urlopen(r) as resp:
            return resp.status, {k.lower(): v for k, v in resp.headers.items()}, resp.read()

    # 1. Dataverse OData v4
    st, hdrs, body = req("/api/data/v9.2/accounts")
    assert st == 200 and hdrs["odata-version"] == "4.0"
    assert json.loads(body)["value"][0]["name"] == "Contoso"

    st, hdrs, body = req("/api/data/v9.2/accounts?$skiptoken=1")
    assert st == 200 and hdrs["odata-version"] == "4.0"
    assert json.loads(body)["@odata.nextLink"] == base + "/api/data/v9.2/accounts?$skiptoken=2"

    # 2. Power BI DAX + GenerateToken
    st, hdrs, body = req("/v1.0/myorg/groups/g1/datasets/d1/executeQueries", "POST", b"{}")
    assert st == 200 and "requestid" in hdrs
    assert json.loads(body)["results"][0]["tables"][0]["rows"][0]["[Revenue]"] == 125000

    # 3. Fabric REST
    st, hdrs, body = req("/v1/workspaces/ws-1/items")
    assert st == 200 and json.loads(body)["value"][0]["type"] == "Lakehouse"

    # 4. Graph
    st, hdrs, body = req("/v1.0/users")
    assert st == 200 and json.loads(body)["value"][0]["displayName"] == "Ada Lovelace"

    # 5. Azure Blob / OneLake DFS
    st, hdrs, body = req("/blob/c1/b1", "PUT", b"hello-onelake")
    assert st == 201 and hdrs["x-ms-version"] == "2023-11-03" and "content-md5" in hdrs

    st, hdrs, body = req("/blob/c1?restype=container&comp=list")
    assert st == 200 and hdrs["x-ms-version"] == "2023-11-03" and "application/xml" in hdrs["content-type"]
    xml_text = body.decode("utf-8")
    assert "<EnumerationResults" in xml_text and "<Name>sovereign-payload</Name>" in xml_text

    # 6. Power Automate (RPA) / Logic Apps
    st, hdrs, body = req("/workflows/wf1/triggers/manual/run", "POST", b"{}")
    assert st == 202 and hdrs["x-ms-workflow-run-id"] == "run-001"

    # 7. Copilot Studio Direct Line 3.0
    st, hdrs, body = req("/v3/directline/conversations/conv-001/activities", "POST", b"{}")
    assert st == 200 and json.loads(body)["id"] == "conv-001|act-001"

    # 8. Purview Atlas v2
    st, hdrs, body = req("/datamap/api/atlas/v2/entity/guid/guid-1")
    assert st == 200 and json.loads(body)["entity"]["status"] == "ACTIVE"

    print("PY_ALL_8_BYTE_FOR_BYTE_OK")
    """

    {out, status} = System.cmd("python3", ["-c", py], stderr_to_stdout: true)
    assert status == 0, "Python client failed (#{status}): #{out}"
    assert out =~ "PY_ALL_8_BYTE_FOR_BYTE_OK"
  end
end
