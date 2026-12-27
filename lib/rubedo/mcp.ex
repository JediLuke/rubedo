defmodule Rubedo.MCP do
  @moduledoc """
  The tool, for a program to drive: a Model Context Protocol server.

  Another program (an assistant, a script) can read the graph on show,
  change it, run it and ask what happened, by the same commands the window
  gives a person. Each request is JSON-RPC; `handle/1` takes one decoded
  request and gives the reply to send, or `nil` when the request is a
  notification and wants none.

  `Rubedo.MCP.Stdio` speaks it over standard input and output, one message
  to a line; `scripts/mcp` starts the tool that way.

  What the server changes is the workspace, the one the window shows. A
  person watching the window sees every change as it is made.
  """

  alias Rubedo.{API, Semantic}
  alias Rubedo.Core.{Diagnostic, Format}

  @protocol "2025-06-18"

  @tools [
    {"status",
     "Where the tool is: the graph on show, whether it is running, problems, and the last notice.",
     %{}},
    {"graph", "The graph on show, as it is saved: its boxes (id, kind, config) and wires.", %{}},
    {"graphs", "The names of every graph in the project.", %{}},
    {"kinds", "The kinds of box there are, each with the config a new one is given.", %{}},
    {"boxes", "The boxes of the graph on show: kind, ports with their types, problems, restarts.",
     %{}},
    {"show", "Put another graph of the project on show.", %{"name" => "string"}},
    {"new_graph", "Add an empty graph to the project and show it.", %{"name" => "string"}},
    {"add_box", "Add a box of a kind to the graph on show. Returns its id.",
     %{"kind" => "string", "config?" => "object"}},
    {"configure", "Replace the config of a box.", %{"box" => "string", "config" => "object"}},
    {"rename", "Give a box another id.", %{"box" => "string", "name" => "string"}},
    {"connect", "Wire an output port to an input port.",
     %{"from_box" => "string", "from_port" => "string", "to_box" => "string", "to_port" => "string"}},
    {"disconnect", "Take a wire away.",
     %{"from_box" => "string", "from_port" => "string", "to_box" => "string", "to_port" => "string"}},
    {"delete", "Delete boxes, and the wires on them.", %{"boxes" => "array"}},
    {"undo", "Undo the last change to the graph.", %{}},
    {"save", "Save the project to its folder, or to another.", %{"dir?" => "string"}},
    {"run", "Run the graph on show.", %{}},
    {"stop", "Stop the run.", %{}},
    {"box_state", "The state a running box holds. path is the box ids from the outermost graph in.",
     %{"path" => "array"}},
    {"history", "The last messages a running box put on an output port, oldest first.",
     %{"path" => "array", "port" => "string"}},
    {"crashes", "The crashes of the run so far: which box, why, and the message it had in hand.",
     %{}},
    {"why", "The chain of messages that led to the last one on an output port, newest first.",
     %{"path" => "array", "port" => "string"}},
    {"why_not", "Why nothing one box sent has reached another: how far each message got.",
     %{"from" => "array", "to" => "array"}},
    {"test", "Run every graph whose name begins 'test ' and report which passed.", %{}}
  ]

  @doc "The reply to one decoded JSON-RPC request, or `nil` if it wants none."
  @spec handle(map) :: map | nil
  def handle(%{"method" => "initialize", "id" => id}) do
    reply(id, %{
      "protocolVersion" => @protocol,
      "capabilities" => %{"tools" => %{}},
      "serverInfo" => %{"name" => "rubedo", "version" => to_string(Application.spec(:rubedo, :vsn))}
    })
  end

  def handle(%{"method" => "ping", "id" => id}), do: reply(id, %{})

  def handle(%{"method" => "tools/list", "id" => id}) do
    reply(id, %{"tools" => for({name, about, takes} <- @tools, do: describe(name, about, takes))})
  end

  def handle(%{"method" => "tools/call", "id" => id, "params" => %{"name" => name} = params}) do
    if List.keymember?(@tools, name, 0) do
      {error?, value} =
        case call(name, Map.get(params, "arguments", %{})) do
          {:error, problem} -> {true, problem}
          {:ok, value} -> {false, value}
        end

      reply(id, %{
        "content" => [%{"type" => "text", "text" => Jason.encode!(plain(value))}],
        "isError" => error?
      })
    else
      refuse(id, -32602, "there is no tool named #{name}")
    end
  end

  # a notification: nothing is owed
  def handle(%{"method" => _} = request) when not is_map_key(request, "id"), do: nil

  def handle(%{"method" => method, "id" => id}),
    do: refuse(id, -32601, "there is no method named #{method}")

  def handle(_), do: refuse(nil, -32600, "not a JSON-RPC request")

  defp reply(id, result), do: %{"jsonrpc" => "2.0", "id" => id, "result" => result}

  defp refuse(id, code, message),
    do: %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => message}}

  defp describe(name, about, takes) do
    properties =
      for {key, type} <- takes, into: %{}, do: {String.trim_trailing(key, "?"), %{"type" => type}}

    required = for {key, _} <- takes, not String.ends_with?(key, "?"), do: key

    %{
      "name" => name,
      "description" => about,
      "inputSchema" => %{
        "type" => "object",
        "properties" => properties,
        "required" => Enum.sort(required)
      }
    }
  end

  # ── the tools ───────────────────────────────────────────────────────────

  defp call("status", _),
    do:
      {:ok,
       Map.merge(Semantic.node(:status), Map.take(Semantic.node(:path), [:graph, :label, :dirty]))}

  defp call("graph", _), do: {:ok, Format.to_data(on_show())}

  defp call("graphs", _),
    do: {:ok, Enum.sort(Map.keys(Rubedo.Runtime.Workspace.contents().library.graphs))}

  defp call("kinds", _), do: {:ok, Rubedo.Kinds.defaults()}

  defp call("boxes", _) do
    {:ok,
     for %{id: {:box, id}} = box <- Semantic.nodes() do
       box
       |> Map.take([:kind, :inputs, :outputs, :types, :problem, :restarts, :fails, :graph?])
       |> Map.put(:id, id)
     end}
  end

  defp call("show", %{"name" => name}) when is_binary(name), do: done(API.show(name))
  defp call("new_graph", %{"name" => name}) when is_binary(name), do: done(API.new_graph(name))

  defp call("add_box", %{"kind" => kind, "config" => config})
       when is_binary(kind) and is_map(config), do: done(API.add(kind, config))

  defp call("add_box", %{"kind" => kind}) when is_binary(kind) do
    if is_map_key(Rubedo.Kinds.defaults(), kind) or kind in graph_names(),
      do: done(API.add(kind)),
      else: {:error, "there is no kind of box named #{kind}"}
  end

  defp call("configure", %{"box" => box, "config" => config})
       when is_binary(box) and is_map(config), do: done(API.configure(box, config))

  defp call("rename", %{"box" => box, "name" => name}) when is_binary(box) and is_binary(name),
    do: done(API.rename(box, name))

  defp call(wire, %{"from_box" => a, "from_port" => p, "to_box" => b, "to_port" => q})
       when wire in ["connect", "disconnect"] and is_binary(a) and is_binary(p) and is_binary(b) and
              is_binary(q) do
    if wire == "connect",
      do: done(API.connect({a, p}, {b, q})),
      else: done(API.disconnect({a, p}, {b, q}))
  end

  defp call("delete", %{"boxes" => boxes}) when is_list(boxes) do
    with {:ok, _} <- done(API.select(boxes)), do: done(API.delete())
  end

  defp call("undo", _), do: done(API.undo())
  defp call("save", %{"dir" => dir}) when is_binary(dir), do: done(API.save(dir))
  defp call("save", args) when map_size(args) == 0, do: done(API.save())
  defp call("run", _), do: done(API.run())
  defp call("stop", _), do: done(API.stop())

  defp call(name, args) when name in ~w(box_state history crashes why why_not) do
    if Semantic.node(:status).running, do: running(name, args), else: {:error, "nothing is running"}
  end

  defp call("test", _) do
    results = API.test_all()

    {:ok,
     Map.new(results, fn {name, result} ->
       {name, Map.take(result, [:passed, :verdicts, :crashes, :problems])}
     end)}
  end

  defp call(name, args),
    do: {:error, "#{name} was given #{Jason.encode!(args)}, which is not what it takes"}

  defp running("box_state", %{"path" => path}) when is_list(path), do: {:ok, API.box_state(path)}

  defp running("history", %{"path" => path, "port" => port}) when is_list(path),
    do: {:ok, API.history(path, port)}

  defp running("crashes", _), do: {:ok, API.crashes()}

  defp running("why", %{"path" => path, "port" => port}) when is_list(path),
    do: {:ok, API.why(path, port)}

  defp running("why_not", %{"from" => from, "to" => to}) when is_list(from) and is_list(to),
    do: {:ok, API.why_not(from, to)}

  defp running(name, args),
    do: {:error, "#{name} was given #{Jason.encode!(args)}, which is not what it takes"}

  defp on_show do
    %{library: library} = Rubedo.Runtime.Workspace.contents()
    Map.fetch!(library.graphs, Semantic.node(:path).graph)
  end

  defp graph_names, do: Map.keys(Rubedo.Runtime.Workspace.contents().library.graphs)

  defp done(:ok), do: {:ok, "done"}
  defp done({:ok, value}), do: {:ok, value}
  defp done({:error, %Diagnostic{message: message}}), do: {:error, message}

  defp done({:error, [%Diagnostic{} | _] = problems}),
    do: {:error, Enum.map(problems, & &1.message)}

  defp done({:error, reason}), do: {:error, to_string(reason)}

  # What a tool answers, as something JSON can carry. Anything that is not
  # already plain data (a tuple, a struct, a pid) is shown as Elixir writes it.
  defp plain(value) when is_binary(value) or is_number(value) or is_boolean(value) or is_nil(value),
    do: value

  defp plain(value) when is_atom(value), do: Atom.to_string(value)
  defp plain(value) when is_list(value), do: Enum.map(value, &plain/1)
  defp plain(%_{} = struct), do: inspect(struct)

  defp plain(value) when is_map(value) do
    Map.new(value, fn {key, v} -> {if(is_binary(key), do: key, else: plain_key(key)), plain(v)} end)
  end

  defp plain(value), do: inspect(value)

  defp plain_key(key) when is_atom(key), do: Atom.to_string(key)
  defp plain_key(key), do: inspect(key)
end

defmodule Rubedo.MCP.Stdio do
  @moduledoc """
  `Rubedo.MCP` over standard input and output: a JSON-RPC message to a line,
  until the input ends.
  """

  @doc "Serve until standard input closes."
  def run do
    case IO.read(:stdio, :line) do
      :eof -> :ok
      line -> line |> answer() |> send_line() |> then(fn _ -> run() end)
    end
  end

  @doc "The line to send back for one line received, or `nil`."
  def answer(line) do
    # what arrives is from outside: text that is not JSON gets an answer, not a crash
    case Jason.decode(line) do
      {:ok, request} ->
        Rubedo.MCP.handle(request)

      {:error, _} ->
        %{
          "jsonrpc" => "2.0",
          "id" => nil,
          "error" => %{"code" => -32700, "message" => "that line is not JSON"}
        }
    end
  end

  defp send_line(nil), do: :ok
  defp send_line(reply), do: IO.puts(:stdio, Jason.encode!(reply))
end
