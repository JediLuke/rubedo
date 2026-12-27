defmodule Rubedo.MCPTest do
  # drives the one workspace
  use ExUnit.Case, async: false

  alias Rubedo.MCP

  setup do
    :ok = Rubedo.API.reset()
    on_exit(fn -> Rubedo.API.stop() end)
    :ok
  end

  defp call(name, args \\ %{}) do
    %{"result" => %{"content" => [%{"type" => "text", "text" => text}], "isError" => error?}} =
      MCP.handle(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{"name" => name, "arguments" => args}
      })

    {if(error?, do: :error, else: :ok), Jason.decode!(text)}
  end

  defp await(fun, left \\ 200) do
    cond do
      value = fun.() -> value
      left == 0 -> flunk("the condition did not hold in time")
      true -> Process.sleep(10) && await(fun, left - 1)
    end
  end

  test "it says what it is and what it offers" do
    assert %{
             "id" => 7,
             "result" => %{
               "protocolVersion" => _,
               "capabilities" => %{"tools" => %{}},
               "serverInfo" => %{"name" => "rubedo"}
             }
           } =
             MCP.handle(%{"jsonrpc" => "2.0", "id" => 7, "method" => "initialize", "params" => %{}})

    assert MCP.handle(%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}) == nil

    %{"result" => %{"tools" => tools}} =
      MCP.handle(%{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"})

    names = Enum.map(tools, & &1["name"])
    assert "add_box" in names and "run" in names and "why_not" in names

    connect = Enum.find(tools, &(&1["name"] == "connect"))
    assert connect["inputSchema"]["required"] == ~w(from_box from_port to_box to_port)
    assert Enum.find(tools, &(&1["name"] == "add_box"))["inputSchema"]["required"] == ["kind"]
  end

  test "a graph is built, run and asked about, all by tool calls" do
    :ok =
      Rubedo.API.reset(
        graphs: [%{"rubedo" => 1, "name" => "main", "nodes" => %{}, "edges" => []}],
        root: "main"
      )

    assert {:ok, "inject"} =
             call("add_box", %{
               "kind" => "inject",
               "config" => %{"payloads" => [1, 2, 3], "every_ms" => 5}
             })

    assert {:ok, "math"} = call("add_box", %{"kind" => "math"})
    assert {:ok, "collect"} = call("add_box", %{"kind" => "collect"})

    assert {:ok, "done"} =
             call("configure", %{"box" => "math", "config" => %{"op" => "mul", "arg" => 10}})

    assert {:ok, "done"} =
             call("connect", %{
               "from_box" => "inject",
               "from_port" => "out",
               "to_box" => "math",
               "to_port" => "in"
             })

    assert {:ok, "done"} =
             call("connect", %{
               "from_box" => "math",
               "from_port" => "out",
               "to_box" => "collect",
               "to_port" => "in"
             })

    assert {:ok, %{"name" => "main", "nodes" => nodes, "edges" => [_, _]}} = call("graph")
    assert nodes["math"] == %{"kind" => "math", "config" => %{"op" => "mul", "arg" => 10}}

    assert {:ok, boxes} = call("boxes")

    assert %{"kind" => "math", "inputs" => ["in"], "problem" => nil} =
             Enum.find(boxes, &(&1["id"] == "math"))

    assert {:ok, "done"} = call("run")
    assert {:ok, %{"running" => true, "graph" => "main"}} = call("status")

    await(fn ->
      match?({:ok, %{"seen" => [30, 20, 10]}}, call("box_state", %{"path" => ["collect"]}))
    end)

    assert {:ok, [10, 20, 30]} = call("history", %{"path" => ["math"], "port" => "out"})
    assert {:ok, []} = call("crashes")
    assert {:ok, [_ | _]} = call("why", %{"path" => ["math"], "port" => "out"})
    assert {:ok, "done"} = call("stop")
    assert {:error, "nothing is running"} = call("history", %{"path" => ["math"], "port" => "out"})
  end

  test "what cannot be done is an error with the reason, and changes nothing" do
    assert {:error, "there is no kind of box named teleport"} =
             call("add_box", %{"kind" => "teleport"})

    assert {:error, "connect was given" <> _} = call("connect", %{"from_box" => "tick"})

    assert {:error, message} =
             call("connect", %{
               "from_box" => "nobody",
               "from_port" => "out",
               "to_box" => "odd",
               "to_port" => "in"
             })

    assert message =~ "nobody"

    # a wire from a port the box does not have can be drawn, and is then a problem of the graph
    assert {:ok, "done"} =
             call("connect", %{
               "from_box" => "tick",
               "from_port" => "nope",
               "to_box" => "even",
               "to_port" => "in"
             })

    assert {:error, [problem | _]} = call("run")
    assert problem =~ "nope"
    assert {:ok, "done"} = call("undo")
    assert {:error, "no_such_box"} = call("delete", %{"boxes" => ["nobody"]})

    assert %{"error" => %{"code" => -32602}} =
             MCP.handle(%{
               "jsonrpc" => "2.0",
               "id" => 1,
               "method" => "tools/call",
               "params" => %{"name" => "nope"}
             })

    assert %{"error" => %{"code" => -32601}} =
             MCP.handle(%{"jsonrpc" => "2.0", "id" => 1, "method" => "nope"})

    assert %{"error" => %{"code" => -32700}} = MCP.Stdio.answer("{not json")
  end

  test "boxes are deleted, the deletion undone, and the tests of a project run" do
    assert {:ok, names} = call("graphs")
    assert "main" in names and "scale" in names
    assert {:ok, "done"} = call("delete", %{"boxes" => ["odd"]})
    {:ok, %{"nodes" => nodes}} = call("graph")
    refute is_map_key(nodes, "odd")
    assert {:ok, "done"} = call("undo")
    {:ok, %{"nodes" => nodes}} = call("graph")
    assert is_map_key(nodes, "odd")

    assert {:ok, kinds} = call("kinds")
    assert %{"op" => _, "arg" => _} = kinds["math"]
    assert {:ok, results} = call("test")
    assert results == %{}
  end
end
