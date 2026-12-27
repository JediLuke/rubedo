defmodule Rubedo.Kinds.Worker do
  @moduledoc """
  A program outside the machine that does a box's work: one per box, spoken
  to in lines of JSON over its standard input and output.

  The worker belongs to the box's process and dies with it. If the worker
  dies, or the box's code throws, the box crashes, and its supervisor
  starts it and a new worker again. The box's state is kept on this side
  and handed over with each message, so new source takes up where the old
  left off, and what crosses must be JSON.
  """

  @programs %{node: {"node", "worker.js", []}, python: {"python3", "worker.py", ["-u"]}}

  @doc "Where the program that runs `language` is, or `nil`."
  def program(language) do
    {name, _script, _args} = Map.fetch!(@programs, language)
    System.find_executable(Application.get_env(:rubedo, language, name))
  end

  def missing(language) do
    {name, _script, _args} = Map.fetch!(@programs, language)
    "#{name} is not installed: there is no #{name} program on the PATH"
  end

  @doc "Start a worker. It is linked to the calling process."
  def open(language) do
    {_name, script, args} = Map.fetch!(@programs, language)
    program = program(language)
    true = is_binary(program)
    script = Path.join(:code.priv_dir(:rubedo), "workers/" <> script)

    Port.open({:spawn_executable, program}, [
      :binary,
      :exit_status,
      {:line, 4_000_000},
      args: args ++ [script]
    ])
  end

  def close(port), do: Port.close(port)

  @doc "Ask the worker one thing and wait for its answer."
  def ask(port, message) do
    true = Port.command(port, [Jason.encode!(message), "\n"])

    receive do
      {^port, {:data, {:eol, line}}} -> Jason.decode!(line)
      {^port, {:exit_status, status}} -> raise "the worker stopped (exit #{status})"
    end
  end

  @doc """
  Whether a worker accepts `load`: `:ok` or `{:error, text}`. Starting a
  program takes a moment and the same question is asked at every edit of
  the graph, so the answer is kept.
  """
  def check(language, load) do
    key = {__MODULE__, language, :crypto.hash(:sha256, :erlang.term_to_binary(load))}

    case :persistent_term.get(key, nil) do
      nil ->
        if program(language) do
          port = open(language)
          answer = accepted(ask(port, load))
          close(port)
          :persistent_term.put(key, answer)
          answer
        else
          {:error, missing(language)}
        end

      answer ->
        answer
    end
  end

  defp accepted(%{"ok" => true}), do: :ok
  defp accepted(%{"error" => text}), do: {:error, text}
end

defmodule Rubedo.Kinds.Script do
  @moduledoc """
  What the boxes written in JavaScript and in Python share.

  The source defines `handle(port, payload, state)`, which returns
  `{"emit": [[port, payload], ...], "state": state}` or
  `{"fail": reason, "state": state}`, and may define `init(config)`, which
  returns the state to begin with. Payloads and state cross as JSON.
  """

  alias Rubedo.Kinds.{Body, Worker}

  def check(language, %{"source" => source} = config) when is_binary(source) do
    with true <- Body.port_names_ok(config),
         do: Worker.check(language, %{op: "load", source: source})
  end

  def init(language, config) do
    worker = load(language, Map.fetch!(config, "source"))
    %{"state" => user} = Worker.ask(worker, %{op: "init", config: config})
    {:ok, [], %{worker: worker, user: user}}
  end

  # new source, a new worker, the same state
  def migrate(language, new, %{worker: worker} = state) do
    Worker.close(worker)
    {:ok, %{state | worker: load(language, Map.fetch!(new, "source"))}}
  end

  defp load(language, source) do
    worker = Worker.open(language)
    %{"ok" => true} = Worker.ask(worker, %{op: "load", source: source})
    worker
  end

  def handle(port, payload, %{worker: worker, user: user} = state) do
    case Worker.ask(worker, %{op: "handle", port: port, payload: payload, state: user}) do
      %{"emit" => emits, "state" => user} ->
        {:ok, for([port, payload] <- emits, do: {:emit, port, payload}), %{state | user: user}}

      %{"fail" => reason, "state" => user} ->
        {:fail, reason, %{state | user: user}}

      # the box's code threw: that is a crash, as it is in any language
      %{"error" => text} ->
        raise text
    end
  end
end

defmodule Rubedo.Kinds.JavaScript do
  @moduledoc """
  A box whose inside is JavaScript, run by Node in a process of its own.

      {"source": "function handle(port, n, state) { return {emit: [[\\"out\\", n * 2]], state} }"}

  See `Rubedo.Kinds.Script`. `handle` must be a `function` declaration.
  This is not a sandbox.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def language, do: "javascript"
  alias Rubedo.Kinds.{Body, Script}

  @impl true
  defdelegate ports(config), to: Body
  @impl true
  def check(%{"source" => _} = config), do: Script.check(:node, config)

  def check(_),
    do: {:error, ~s|javascript needs {"source": "function handle(port, payload, state) { ... }"}|}

  @impl true
  def init(config, _context), do: Script.init(:node, config)
  @impl true
  def effect(_config), do: :io
  @impl true
  def migrate(_old, new, state), do: Script.migrate(:node, new, state)
  @impl true
  defdelegate handle(port, payload, state), to: Script
end

defmodule Rubedo.Kinds.Python do
  @moduledoc """
  A box whose inside is Python, run by `python3` in a process of its own.

      {"source": "def handle(port, n, state):\\n    return {\\"emit\\": [[\\"out\\", n * 2]], \\"state\\": state}"}

  See `Rubedo.Kinds.Script`. This is not a sandbox.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def language, do: "python"
  alias Rubedo.Kinds.{Body, Script}

  @impl true
  defdelegate ports(config), to: Body
  @impl true
  def check(%{"source" => _} = config), do: Script.check(:python, config)
  def check(_), do: {:error, ~s|python needs {"source": "def handle(port, payload, state): ..."}|}
  @impl true
  def init(config, _context), do: Script.init(:python, config)
  @impl true
  def effect(_config), do: :io
  @impl true
  def migrate(_old, new, state), do: Script.migrate(:python, new, state)
  @impl true
  defdelegate handle(port, payload, state), to: Script
end

defmodule Rubedo.Kinds.Wasm do
  @moduledoc """
  A box that holds a WebAssembly module and calls one function of it.

      {"module": "<the module's bytes, in base64>", "export": "add"}

  A message on `in` is the function's arguments: a number, or a list of
  them. Its result leaves on `out`. The module is given nothing to import,
  so it can compute and do nothing else: this one is a sandbox. Node runs
  it, in a process of its own.
  """
  @behaviour Rubedo.Core.Kind
  alias Rubedo.Kinds.Worker

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: [%{name: "out", type: "number"}]}

  @impl true
  def check(%{"module" => module, "export" => export})
      when is_binary(module) and is_binary(export) do
    case Base.decode64(module) do
      {:ok, <<0, "asm", _::binary>>} -> Worker.check(:node, load(module, export))
      {:ok, _} -> {:error, "module is not WebAssembly: it does not begin \\0asm"}
      :error -> {:error, "module is the bytes of a WebAssembly module in base64"}
    end
  end

  def check(_), do: {:error, ~s|wasm needs {"module": base64, "export": name}|}

  defp load(module, export), do: %{op: "wasm_load", module: module, export: export}

  @impl true
  def init(%{"module" => module, "export" => export}, _context) do
    worker = Worker.open(:node)
    %{"ok" => true, "takes" => takes} = Worker.ask(worker, load(module, export))
    {:ok, [], %{worker: worker, takes: takes}}
  end

  @impl true
  def handle("in", payload, %{worker: worker, takes: takes} = state) do
    args = List.wrap(payload)

    cond do
      not Enum.all?(args, &is_number/1) ->
        {:fail, "the function takes numbers", state}

      length(args) != takes ->
        {:fail, "the function takes #{takes} numbers, and was given #{length(args)}", state}

      true ->
        case Worker.ask(worker, %{op: "wasm_call", args: args}) do
          %{"value" => value} -> {:ok, [{:emit, "out", value}], state}
          # a trap inside the module: this message fails, the module is still good
          %{"error" => text} -> {:fail, text, state}
        end
    end
  end
end
