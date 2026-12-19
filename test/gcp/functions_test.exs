defmodule Smalt.GCP.FunctionsTest do
  use ExUnit.Case, async: false

  alias Smalt.GCP.{CloudRun, Functions}

  defmodule Handlers do
    def echo(data), do: {:ok, %{"echo" => data}}
    def fail(_), do: {:error, :nope}
    def boom(_), do: raise("kaput")
    def bare(data), do: data
  end

  @h "Elixir.Smalt.GCP.FunctionsTest.Handlers"

  defp uniq, do: "p#{System.unique_integer([:positive])}"

  test "create/get/list/delete with typed errors" do
    p = uniq()
    assert {:ok, f} = Functions.create_function(p, "l", "fn-a", %{"entryPoint" => "#{@h}.echo"})
    assert f["state"] == "ACTIVE" and f["name"] == "projects/#{p}/locations/l/functions/fn-a"
    assert {:error, {409, "ALREADY_EXISTS", _}} = Functions.create_function(p, "l", "fn-a", %{"entryPoint" => "x.y"})
    assert {:error, {400, "INVALID_ARGUMENT", _}} = Functions.create_function(p, "l", "Bad_Id", %{"entryPoint" => "x.y"})
    assert {:error, {400, "INVALID_ARGUMENT", _}} = Functions.create_function(p, "l", "fn-b", %{})
    assert {:ok, %{"entryPoint" => _}} = Functions.get_function(p, "l", "fn-a")
    assert {:error, {404, "NOT_FOUND", _}} = Functions.get_function(p, "l", "nope")
    assert length(Functions.list_functions(p, "l")) == 1
    assert {:ok, %{}} = Functions.delete_function(p, "l", "fn-a")
    assert {:error, {404, _, _}} = Functions.delete_function(p, "l", "fn-a")
    assert Functions.list_functions(p, "l") == []
  end

  test "call runs real handler: ok, error, raise, bare, unresolvable, missing fn" do
    p = uniq()

    for {id, fun} <- [{"e", "echo"}, {"f", "fail"}, {"r", "boom"}, {"b", "bare"}, {"u", "missing"}] do
      {:ok, _} = Functions.create_function(p, "l", id, %{"entryPoint" => "#{@h}.#{fun}"})
    end

    assert {:ok, %{"result" => %{"echo" => %{"a" => 1}}, "executionId" => "exec-" <> _}} =
             Functions.call(p, "l", "e", %{"a" => 1})

    assert {:ok, %{"error" => ":nope"}} = Functions.call(p, "l", "f", %{})
    assert {:ok, %{"error" => "kaput"}} = Functions.call(p, "l", "r", %{})
    assert {:ok, %{"result" => 5}} = Functions.call(p, "l", "b", 5)
    assert {:ok, %{"error" => "entry point" <> _}} = Functions.call(p, "l", "u", %{})
    assert {:error, {404, _, _}} = Functions.call(p, "l", "ghost", %{})
  end

  test "invoke_service requires an existing Run service" do
    p = uniq()
    assert {:error, {404, _, _}} = Functions.invoke_service(p, "l", "svc", "#{@h}.echo", 1)
    {:ok, _} = CloudRun.create_service(p, "l", "svc", %{})
    assert {:ok, %{"result" => %{"echo" => 1}}} = Functions.invoke_service(p, "l", "svc", "#{@h}.echo", 1)
  end
end

defmodule Smalt.GCP.Handlers.AllowlistLocal do
  @moduledoc false
  def echo(x), do: {:ok, %{"echo" => x}}
end

defmodule Smalt.GCP.FunctionsHandlerAllowlistTest do
  use ExUnit.Case, async: false

  alias Smalt.GCP.{CloudTasks, Functions}

  defp uniq, do: "p#{System.unique_integer([:positive])}"

  test "File / Elixir.File handlers are refused at create_function" do
    p = uniq()

    for ep <- ["File.read", "Elixir.File.read", "Elixir.System.halt"] do
      assert {:error, {400, "INVALID_ARGUMENT", _}} =
               Functions.create_function(p, "l", "fn-x", %{"entryPoint" => ep})
    end

    assert Functions.list_functions(p, "l") == []
  end

  test "malformed entry points are refused" do
    p = uniq()

    for ep <- ["File..read", "A.B.C.D.E.F.G.read", "1File.read", "File.re ad"] do
      assert {:error, {400, "INVALID_ARGUMENT", _}} =
               Functions.create_function(p, "l", "fn-y", %{"entryPoint" => ep})
    end
  end

  test "File handler is refused at create_task and update_function" do
    p = uniq()
    {:ok, _} = CloudTasks.create_queue(p, "l", "q")

    assert {:error, {400, "INVALID_ARGUMENT", _}} =
             CloudTasks.create_task(p, "l", "q", %{"name" => "t", "functionEntryPoint" => "Elixir.File.read"})

    assert CloudTasks.list_tasks(p, "l", "q") == []

    {:ok, _} =
      Functions.create_function(p, "l", "fn-ok", %{
        "entryPoint" => "Elixir.Smalt.GCP.Handlers.AllowlistLocal.echo"
      })

    assert {:error, {400, "INVALID_ARGUMENT", _}} =
             Functions.update_function(p, "l", "fn-ok", %{"entryPoint" => "Elixir.File.read"})
  end

  test "resolve refuses a File handler even when it bypasses create-time admission" do
    assert %{"error" => "entry point Elixir.File.read not resolvable"} =
             Functions.run_handler("Elixir.File.read", "/etc/hosts")

    assert %{"error" => "entry point File.read not resolvable"} =
             Functions.run_handler("File.read", "/etc/hosts")
  end

  test "allowlisted handler namespace still resolves (length > 3 branch, local module)" do
    assert Code.ensure_loaded?(Smalt.GCP.Handlers.AllowlistLocal)

    assert %{"result" => %{"echo" => 1}} =
             Functions.run_handler("Elixir.Smalt.GCP.Handlers.AllowlistLocal.echo", 1)

    assert %{"result" => %{"echo" => 2}} =
             Functions.run_handler("Smalt.GCP.Handlers.AllowlistLocal.echo", 2)
  end

  test "a loaded module outside the allowlist is refused despite exporting the function" do
    assert Code.ensure_loaded?(Smalt.GCP.Functions)

    assert %{"error" => "entry point Elixir.Smalt.GCP.Functions.call not resolvable"} =
             Functions.run_handler("Elixir.Smalt.GCP.Functions.call", 1)
  end
end
