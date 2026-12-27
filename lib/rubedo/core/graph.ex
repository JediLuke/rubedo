defmodule Rubedo.Core.Node do
  @moduledoc """
  A box in a graph: what kind it is and how it is set up.

  `kind` names either a kind of node or another graph. Which one is for the
  library to say.
  """

  @enforce_keys [:id, :kind]
  defstruct [:id, :kind, config: %{}]

  @type t :: %__MODULE__{id: binary, kind: binary, config: map}
end

defmodule Rubedo.Core.Edge do
  @moduledoc """
  A wire from an output port to an input port.

  A wire holds at most `capacity` messages that the far end has not finished
  with. `overflow` says what the near end does when it has one more:

    * `:block` — stop taking input until there is room
    * `:drop` — throw the message away, and say so
    * `:latest` — keep only the newest message that did not fit, and
      send it when there is room
    * `:crash` — crash
  """

  @enforce_keys [:from, :to]
  defstruct [:from, :to, capacity: 16, overflow: :block]

  @type endpoint :: {node :: term, port :: binary}
  @type overflow :: :block | :drop | :latest | :crash
  @type t :: %__MODULE__{from: endpoint, to: endpoint, capacity: pos_integer, overflow: overflow}

  @overflows [:block, :drop, :latest, :crash]
  def overflows, do: @overflows
end

defmodule Rubedo.Core.Graph do
  @moduledoc """
  A definition: named boxes and the wires between them.

  A graph says what its own ports are by holding `input` and `output` boxes.
  An `input` box set up with `"port" => "x"` is the inside of the graph's
  input port `x`; the same goes for `output`. A `"type"` beside the name
  says what the port carries.

  The ports can also be pinned: written down in `pinned`, as a promise to
  every graph that uses this one as a box. A pinned graph whose boxes no
  longer match what it promised is refused, so that changing the inside of
  a box cannot quietly change its outside.
  """

  alias Rubedo.Core.{Edge, Node}

  @enforce_keys [:name]
  defstruct [:name, nodes: %{}, edges: [], pinned: nil]

  @type port_spec :: %{name: binary, type: binary}
  @type ports :: %{in: [port_spec], out: [port_spec]}
  @type t :: %__MODULE__{
          name: binary,
          nodes: %{binary => Node.t()},
          edges: [Edge.t()],
          pinned: ports | nil
        }

  @input "input"
  @output "output"

  def input_kind, do: @input
  def output_kind, do: @output

  @spec new(binary) :: t
  def new(name) when is_binary(name), do: %__MODULE__{name: name}

  @doc "Add a box. Its id must be new."
  @spec add_node(t, binary, binary, map) :: t
  def add_node(%__MODULE__{nodes: nodes} = graph, id, kind, config \\ %{})
      when is_binary(id) and is_binary(kind) and is_map(config) and not is_map_key(nodes, id) do
    %{graph | nodes: Map.put(nodes, id, %Node{id: id, kind: kind, config: config})}
  end

  @doc "Add a wire from `{node, port}` to `{node, port}`."
  @spec connect(t, Edge.endpoint(), Edge.endpoint(), keyword) :: t
  def connect(%__MODULE__{} = graph, {_, _} = from, {_, _} = to, opts \\ []) do
    edge = struct!(%Edge{from: from, to: to}, opts)
    %{graph | edges: graph.edges ++ [edge]}
  end

  @doc "The ports this graph has when it is used as a box in another."
  @spec interface(t) :: %{in: [binary], out: [binary]}
  def interface(%__MODULE__{nodes: nodes}) do
    %{in: marked(nodes, @input), out: marked(nodes, @output)}
  end

  @doc "The same, with what each port carries, in order of name."
  @spec ports(t) :: ports
  def ports(%__MODULE__{nodes: nodes}) do
    %{in: typed(nodes, @input), out: typed(nodes, @output)}
  end

  defp typed(nodes, kind) do
    Enum.sort(
      for {_id, %Node{kind: ^kind, config: %{"port" => port} = config}} <- nodes do
        %{name: port, type: Map.get(config, "type", "any")}
      end
    )
  end

  @doc "Pin the graph's ports as they now are."
  @spec pin(t) :: t
  def pin(%__MODULE__{} = graph), do: %{graph | pinned: ports(graph)}

  @spec unpin(t) :: t
  def unpin(%__MODULE__{} = graph), do: %{graph | pinned: nil}

  defp marked(nodes, kind) do
    for {_id, %Node{kind: ^kind, config: %{"port" => port}}} <- nodes, do: port
  end
end
