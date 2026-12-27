defmodule Rubedo.Kinds.Code do
  @moduledoc """
  A box whose inside is Elixir.

      {"source": "def handle(\\"in\\", n, state), do: {:ok, [{:emit, \\"out\\", n * 2}], state}",
       "in": ["in"], "out": ["out"], "types": {"in": "number"}}

  `source` is the body of a module. It defines `handle/3`, which answers as
  any kind does (`{:ok, actions, state}` or `{:fail, reason, state}`), and
  may define `init/1`, which is given the box's config and answers with the
  state to begin with (`nil` when there is none).

  The source is compiled when the box starts, into a module whose name the
  host chooses from the box's path, never one the source chooses. Each
  message is a fully qualified call into that module, so when the source
  changes while the graph runs, the next message runs the new code with the
  state the old code left.

  This is not a sandbox. The code runs in the same machine as the tool and
  can do whatever Elixir can.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def language, do: "elixir"

  @impl true
  def ports(config) do
    types = Map.get(config, "types", %{})
    port = fn name -> %{name: name, type: Map.get(types, name, "any")} end

    %{
      in: Enum.map(Map.get(config, "in", ["in"]), port),
      out: Enum.map(Map.get(config, "out", ["out"]), port)
    }
  end

  @impl true
  def check(%{"source" => source} = config) when is_binary(source) do
    names = Map.get(config, "in", []) ++ Map.get(config, "out", [])

    with true <- Enum.all?(names, &is_binary/1) || {:error, "port names are text"},
         {:ok, quoted} <- parse(source) do
      if defines_module?(quoted),
        do: {:error, "the source is the inside of a module, and may not define another"},
        else: :ok
    end
  end

  def check(_), do: {:error, ~s|elixir needs {"source": "def handle(port, payload, state) ..."}|}

  defp parse(source) do
    case Code.string_to_quoted(source) do
      {:ok, quoted} -> {:ok, quoted}
      {:error, {meta, message, token}} -> {:error, "line #{meta[:line]}: #{text(message)}#{token}"}
    end
  end

  defp text({before, later}), do: before <> later
  defp text(message), do: message

  defp defines_module?(quoted) do
    {_, found} =
      Macro.prewalk(quoted, false, fn
        {:defmodule, _, _} = node, _ -> {node, true}
        node, found -> {node, found}
      end)

    found
  end

  @impl true
  def init(config, %{path: path}) do
    module = compile(path, Map.fetch!(config, "source"))
    user = if function_exported?(module, :init, 1), do: module.init(config), else: nil
    {:ok, [], %{module: module, user: user}}
  end

  @impl true
  def effect(_config), do: :io

  # new source, same state
  @impl true
  def migrate(_old, new, %{module: module} = state) do
    path = module_path(module)
    ^module = compile(path, Map.fetch!(new, "source"))
    {:ok, state}
  end

  @impl true
  def handle(port, payload, %{module: module, user: user} = state) do
    case module.handle(port, payload, user) do
      {:ok, actions, user} -> {:ok, actions, %{state | user: user}}
      {:fail, reason, user} -> {:fail, reason, %{state | user: user}}
    end
  end

  # One module per box, named from where the box is. A name is never given
  # back to the machine, so there must be as many as there are boxes and no
  # more: not one per edit.
  defp compile(path, source) do
    name = module_name(path)
    quoted = Code.string_to_quoted!(source)
    :persistent_term.put({__MODULE__, name}, path)

    # compiling the same name again is the point, not a mistake to warn of
    Code.put_compiler_option(:ignore_module_conflict, true)
    {:module, ^name, _binary, _} = Module.create(name, quoted, Macro.Env.location(__ENV__))

    name
  end

  defp module_name(path) do
    hash =
      :crypto.hash(:sha256, :erlang.term_to_binary(path)) |> Base.encode16() |> binary_part(0, 16)

    Module.concat(Rubedo.User, "Box" <> hash)
  end

  defp module_path(module), do: :persistent_term.get({__MODULE__, module})
end
