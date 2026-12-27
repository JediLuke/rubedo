defmodule Rubedo.Kinds.Body do
  @moduledoc """
  What the boxes written in a language share, whatever the language.

  The contract is one: `handle(port, payload, state)` answers
  `{ok, actions, state}` or `{fail, reason, state}`, where an action is
  `{emit, port, payload}` and port names are binaries; `init(config)`, if it
  is there, gives the state to begin with. Each language says that in its
  own words.

  The source is compiled into a module whose name the tool chooses from the
  box's path and the language, never one the source chooses. There are as
  many such modules as there are boxes, however often their source changes.
  """

  @doc "The ports a box of code declares in its config: `in`, `out`, and `types` by port name."
  def ports(config) do
    types = Map.get(config, "types", %{})
    port = fn name -> %{name: name, type: Map.get(types, name, "any")} end

    %{
      in: Enum.map(Map.get(config, "in", ["in"]), port),
      out: Enum.map(Map.get(config, "out", ["out"]), port)
    }
  end

  def port_names_ok(config) do
    names = Map.get(config, "in", []) ++ Map.get(config, "out", [])
    Enum.all?(names, &is_binary/1) || {:error, "port names are text"}
  end

  @doc "The module a box at `path` written in `language` is compiled into."
  def module_name(path, language) do
    hash =
      :crypto.hash(:sha256, :erlang.term_to_binary(path)) |> Base.encode16() |> binary_part(0, 16)

    Module.concat(Rubedo.User, language <> hash)
  end

  @doc "Put a compiled module in the machine, in place of the one of that name before it."
  def load(module, binary, from) do
    {:module, ^module} = :code.load_binary(module, String.to_charlist(from), binary)
    # code two versions back is thrown out by the machine, and a process still in it killed.
    # A host is never in a box's code between messages, so there is none to kill.
    :code.purge(module)
    module
  end

  @doc "Begin: the state `init/1` gives, or none."
  def start(module, config) do
    if function_exported?(module, :init, 1), do: module.init(config), else: nil
  end

  @doc "One message through the box's code."
  def handle(port, payload, %{module: module, user: user} = state) do
    case module.handle(port, payload, user) do
      {:ok, actions, user} -> {:ok, actions, %{state | user: user}}
      {:fail, reason, user} -> {:fail, reason, %{state | user: user}}
    end
  end

  @doc "The problems a compiler found, as one line of text: the first, and how many more."
  def first([first | rest]),
    do: if(rest == [], do: first, else: "#{first} (and #{length(rest)} more)")

  @doc "Erlang-style compiler diagnostics as text, with their lines."
  def diagnostics(list) do
    for {_file, infos} <- list, {location, module, description} <- infos do
      line =
        case location do
          {line, _column} -> line
          line when is_integer(line) -> line
          _ -> nil
        end

      text = IO.chardata_to_string(module.format_error(description))
      if line, do: "line #{line}: #{text}", else: text
    end
  end
end
