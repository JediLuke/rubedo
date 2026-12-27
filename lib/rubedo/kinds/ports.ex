defmodule Rubedo.Kinds.Input do
  @moduledoc """
  The inside of a graph's input port.

  In a graph used as a box, a wire that ends on the box's port `x` carries
  on from the `input` box set up with `"port" => "x"`, and this box does not
  run at all. In the outermost graph it does run: it is where a message put
  in from outside begins.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(config), do: %{in: [], out: [%{name: "out", type: Map.get(config, "type", "any")}]}

  @impl true
  def check(%{"port" => port} = config) when is_binary(port), do: Rubedo.Kinds.Input.type_ok(config)
  def check(_), do: {:error, ~s(an input box names its port: {"port": "x"})}

  @doc false
  def type_ok(config) do
    if Rubedo.Core.Type.known?(Map.get(config, "type", "any")),
      do: :ok,
      else: {:error, "a port's type is one of #{Enum.join(Rubedo.Core.Type.all(), ", ")}"}
  end

  @impl true
  def init(_config, _context), do: {:ok, [], nil}

  @impl true
  def effect(_config), do: :pure

  @impl true
  def handle("in", payload, state), do: {:ok, [{:emit, "out", payload}], state}
end

defmodule Rubedo.Kinds.Output do
  @moduledoc """
  The inside of a graph's output port. See `Rubedo.Kinds.Input`.

  In the outermost graph it is where a message leaves: it keeps the last
  one, and anything watching the run sees each arrive.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(config), do: %{in: [%{name: "in", type: Map.get(config, "type", "any")}], out: []}

  @impl true
  def check(%{"port" => port} = config) when is_binary(port), do: Rubedo.Kinds.Input.type_ok(config)
  def check(_), do: {:error, ~s(an output box names its port: {"port": "x"})}

  @impl true
  def init(_config, _context), do: {:ok, [], nil}

  @impl true
  def handle("in", payload, _last), do: {:ok, [], {:last, payload}}
end
