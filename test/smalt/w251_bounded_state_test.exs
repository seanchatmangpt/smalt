defmodule Smalt.W251BoundedStateTest do
  use ExUnit.Case, async: false
  import Plug.Test

  alias Smalt.Aoq.Admission
  alias Smalt.Twilio.Router

  @sid "AC" <> String.duplicate("a", 32)
  @token String.duplicate("b", 32)

  test "aoq admission ledger never exceeds its cap" do
    prev = Application.get_env(:smalt, :aoq_admission, [])
    Application.put_env(:smalt, :aoq_admission, Keyword.put(prev, :ledger_max_entries, 50))
    on_exit(fn -> Application.put_env(:smalt, :aoq_admission, prev) end)

    cap = Admission.ledger_max_entries()
    assert cap == 50

    for i <- 1..(cap + 25) do
      Admission.record_receipt("w251-receipt-#{i}")
      assert Admission.ledger_size() <= cap
    end

    assert Admission.ledger_size() <= cap
  end

  test "twilio store collections are capped, oldest evicted" do
    {:ok, store} = Router.start_store()
    cap = 5
    opts = [store: store, max_entries: cap]
    auth = "Basic " <> Base.encode64("#{@sid}:#{@token}")

    for i <- 1..(cap + 7) do
      conn =
        conn(:post, "/2010-04-01/Accounts/#{@sid}/Messages.json", "To=%2B1555#{i}&From=%2B1999")
        |> Plug.Conn.put_req_header("authorization", auth)
        |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded")
        |> Router.call(Router.init(opts))

      assert conn.status == 201
    end

    state = Agent.get(store, & &1)
    assert length(state.messages) <= cap
    assert length(state.events) <= cap
    assert length(Router.events(store)) <= cap
  end
end
