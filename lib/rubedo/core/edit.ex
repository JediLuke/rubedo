defmodule Rubedo.Core.Edit do
  @moduledoc """
  Changes to the graphs of a library, each a pure function from one library
  to the next.

  Something a person could ask for by mistake (a wire to a box that is not
  there, a name already taken) comes back as `{:error, diagnostic}`. Asking
  for a change to a graph the library does not hold is a programming error
  and crashes.
  """

  alias Rubedo.Core.{Diagnostic, Edge, Graph, Library, Node}

  @type result :: {:ok, Library.t()} | {:error, Diagnostic.t()}

  @doc "A new, empty graph."
  @spec new_graph(Library.t(), binary) :: result
  def new_graph(%Library{graphs: graphs, kinds: kinds} = library, name) when is_binary(name) do
    cond do
      String.trim(name) == "" -> error(:bad_name, "a graph needs a name")
      is_map_key(graphs, name) -> error(:name_taken, "there is already a graph named #{name}")
      is_map_key(kinds, name) -> error(:name_taken, "#{name} is the name of a kind of box")
      true -> {:ok, Library.put(library, Graph.new(name))}
    end
  end

  @doc "Add a box of `kind`. Its name is the kind's, numbered if that is taken."
  @spec add_node(Library.t(), binary, binary, map) ::
          {:ok, Library.t(), binary} | {:error, Diagnostic.t()}
  def add_node(%Library{} = library, graph, kind, config) when is_map(config) do
    %Graph{nodes: nodes} = fetch(library, graph)

    cond do
      Library.resolve(library, kind) == :unknown ->
        error(:unknown_kind, "there is no kind of box named #{kind}")

      kind == graph or inside?(library, kind, graph) ->
        error(:graph_inside_itself, "#{graph} cannot hold #{kind}: #{kind} holds #{graph}")

      true ->
        id = fresh(kind, Map.keys(nodes))
        {:ok, change(library, graph, &Graph.add_node(&1, id, kind, config)), id}
    end
  end

  # whether the graph named `outer` holds, at any depth, a box that is the graph `inner`
  defp inside?(library, outer, inner) do
    case Library.resolve(library, outer) do
      {:graph, %Graph{nodes: nodes}} ->
        Enum.any?(nodes, fn {_, %Node{kind: kind}} ->
          kind == inner or inside?(library, kind, inner)
        end)

      _ ->
        false
    end
  end

  @doc "Take boxes out, with every wire that touches them."
  @spec delete_nodes(Library.t(), binary, [binary]) :: result
  def delete_nodes(%Library{} = library, graph, ids) do
    {:ok,
     change(library, graph, fn %Graph{nodes: nodes, edges: edges} = g ->
       gone? = fn {id, _port} -> id in ids end

       %{
         g
         | nodes: Map.drop(nodes, ids),
           edges: Enum.reject(edges, &(gone?.(&1.from) or gone?.(&1.to)))
       }
     end)}
  end

  @doc "Join an output port to an input port."
  @spec connect(Library.t(), binary, Edge.endpoint(), Edge.endpoint(), keyword) :: result
  def connect(%Library{} = library, graph, {from, _} = a, {to, _} = b, opts \\ []) do
    %Graph{nodes: nodes, edges: edges} = fetch(library, graph)

    cond do
      not is_map_key(nodes, from) ->
        error(:unknown_node, "there is no box named #{from}")

      not is_map_key(nodes, to) ->
        error(:unknown_node, "there is no box named #{to}")

      Enum.any?(edges, &(&1.from == a and &1.to == b)) ->
        error(:duplicate_wire, "that wire is already there")

      true ->
        {:ok, change(library, graph, &Graph.connect(&1, a, b, opts))}
    end
  end

  @doc "Take a wire out."
  @spec disconnect(Library.t(), binary, Edge.endpoint(), Edge.endpoint()) :: result
  def disconnect(%Library{} = library, graph, a, b) do
    {:ok,
     change(library, graph, fn g ->
       %{g | edges: Enum.reject(g.edges, &(&1.from == a and &1.to == b))}
     end)}
  end

  @doc "Change how a wire is set up: its `capacity:` and `overflow:`."
  @spec set_wire(Library.t(), binary, Edge.endpoint(), Edge.endpoint(), keyword) :: result
  def set_wire(%Library{} = library, graph, a, b, opts) do
    {:ok,
     change(library, graph, fn g ->
       edges = Enum.map(g.edges, &if(&1.from == a and &1.to == b, do: struct!(&1, opts), else: &1))
       %{g | edges: edges}
     end)}
  end

  @doc "Replace a box's config."
  @spec set_config(Library.t(), binary, binary, map) :: result
  def set_config(%Library{} = library, graph, id, config) when is_map(config) do
    %Graph{nodes: %{^id => node}} = fetch(library, graph)
    {:ok, change(library, graph, &%{&1 | nodes: Map.put(&1.nodes, id, %{node | config: config})})}
  end

  @doc "Give a box another name. Its wires follow it."
  @spec rename_node(Library.t(), binary, binary, binary) :: result
  def rename_node(%Library{} = library, graph, id, new) when is_binary(new) do
    %Graph{nodes: %{^id => node} = nodes} = fetch(library, graph)

    cond do
      new == id ->
        {:ok, library}

      String.trim(new) == "" ->
        error(:bad_name, "a box needs a name")

      is_map_key(nodes, new) ->
        error(:name_taken, "there is already a box named #{new}")

      true ->
        swap = fn
          {^id, port} -> {new, port}
          other -> other
        end

        {:ok,
         change(library, graph, fn g ->
           %{
             g
             | nodes: g.nodes |> Map.delete(id) |> Map.put(new, %{node | id: new}),
               edges: Enum.map(g.edges, &%{&1 | from: swap.(&1.from), to: swap.(&1.to)})
           }
         end)}
    end
  end

  @doc "Pin, or unpin, the ports of a graph."
  @spec pin(Library.t(), binary, boolean) :: result
  def pin(%Library{} = library, graph, true), do: {:ok, change(library, graph, &Graph.pin/1)}
  def pin(%Library{} = library, graph, false), do: {:ok, change(library, graph, &Graph.unpin/1)}

  # ── grouping ────────────────────────────────────────────────────────────

  @doc """
  Put some boxes of a graph into a new graph, and one box of that graph in
  their place.

  Every wire that crossed into the group becomes an input port of the new
  graph, one for each thing outside that fed it; every wire that crossed out
  becomes an output port, one for each port inside that fed the outside. The
  whole behaves exactly as before: grouping changes the picture and never
  what the data does.
  """
  @spec group(Library.t(), binary, [binary], binary) ::
          {:ok, Library.t(), binary} | {:error, Diagnostic.t()}
  def group(%Library{} = library, graph, ids, name) do
    %Graph{nodes: nodes, edges: edges} = outer = fetch(library, graph)
    ids = Enum.uniq(ids)
    marker? = fn id -> nodes[id].kind in [Graph.input_kind(), Graph.output_kind()] end

    with {:ok, library} <- new_graph(library, name),
         true <- ids != [] || error(:nothing_selected, "select the boxes to group"),
         true <-
           Enum.all?(ids, &is_map_key(nodes, &1)) ||
             error(:unknown_node, "a selected box is not in #{graph}"),
         false <-
           Enum.any?(ids, marker?) &&
             error(:cannot_group, "a graph's own input and output boxes cannot be grouped") do
      in? = fn {id, _} -> id in ids end
      {inside, rest} = Enum.split_with(edges, &(in?.(&1.from) and in?.(&1.to)))
      {incoming, rest} = Enum.split_with(rest, &in?.(&1.to))
      {outgoing, untouched} = Enum.split_with(rest, &in?.(&1.from))

      box = fresh(name, Map.keys(nodes) -- ids)

      # one input port for each thing outside that feeds the group
      {ins, _} =
        incoming
        |> Enum.group_by(& &1.from)
        |> Enum.sort()
        |> Enum.map_reduce([], fn {source, wires}, taken ->
          port = fresh(elem(hd(wires).to, 1), taken)
          {{port, source, wires}, [port | taken]}
        end)

      # one output port for each port inside that feeds the outside
      {outs, _} =
        outgoing
        |> Enum.group_by(& &1.from)
        |> Enum.sort()
        |> Enum.map_reduce([], fn {source, wires}, taken ->
          port = fresh(elem(source, 1), taken)
          {{port, source, wires}, [port | taken]}
        end)

      inner = %Graph{name: name, nodes: Map.take(nodes, ids), edges: inside}

      inner =
        Enum.reduce(ins, inner, fn {port, _source, wires}, g ->
          marker = fresh("in " <> port, Map.keys(g.nodes))
          g = Graph.add_node(g, marker, Graph.input_kind(), %{"port" => port})
          %{g | edges: g.edges ++ Enum.map(wires, &%{&1 | from: {marker, "out"}})}
        end)

      inner =
        Enum.reduce(outs, inner, fn {port, source, wires}, g ->
          marker = fresh("out " <> port, Map.keys(g.nodes))
          g = Graph.add_node(g, marker, Graph.output_kind(), %{"port" => port})
          %{g | edges: g.edges ++ [%{hd(wires) | from: source, to: {marker, "in"}}]}
        end)

      outer_edges =
        untouched ++
          Enum.map(ins, fn {port, source, wires} -> %{hd(wires) | from: source, to: {box, port}} end) ++
          Enum.flat_map(outs, fn {port, _source, wires} ->
            Enum.map(wires, &%{&1 | from: {box, port}})
          end)

      outer = %{
        outer
        | nodes: nodes |> Map.drop(ids) |> Map.put(box, %Node{id: box, kind: name, config: %{}}),
          edges: outer_edges
      }

      {:ok, library |> Library.put(inner) |> Library.put(outer), box}
    end
  end

  @doc """
  The opposite of `group/4`: put what is inside a box that is a graph where
  the box was. The graph the box was made from stays in the library.
  """
  @spec ungroup(Library.t(), binary, binary) ::
          {:ok, Library.t(), [binary]} | {:error, Diagnostic.t()}
  def ungroup(%Library{} = library, graph, id) do
    %Graph{nodes: %{^id => %Node{kind: kind}} = nodes, edges: edges} = outer = fetch(library, graph)

    case Library.resolve(library, kind) do
      {:graph, %Graph{nodes: inner_nodes, edges: inner_edges}} ->
        marker? = fn node -> node.kind in [Graph.input_kind(), Graph.output_kind()] end
        {markers, real} = Enum.split_with(Map.values(inner_nodes), marker?)

        {names, _} =
          Enum.map_reduce(real, Map.keys(nodes) -- [id], fn node, taken ->
            new = fresh(node.id, taken)
            {{node.id, new}, [new | taken]}
          end)

        names = Map.new(names)
        port_of = Map.new(markers, &{&1.id, {&1.kind, &1.config["port"]}})

        # A point where a wire crosses the edge of the box: the box's port on
        # the outside, the marker box on the inside. Both become one junction.
        inner_end = fn {node, port} ->
          case port_of do
            %{^node => {_kind, name}} -> {:junction, name, port_side(port)}
            _ -> {Map.fetch!(names, node), port}
          end
        end

        outer_end = fn
          {^id, port}, side -> {:junction, port, side}
          other, _side -> other
        end

        all =
          Enum.map(edges, &%{&1 | from: outer_end.(&1.from, :out), to: outer_end.(&1.to, :in)}) ++
            Enum.map(inner_edges, &%{&1 | from: inner_end.(&1.from), to: inner_end.(&1.to)})

        outer = %{
          outer
          | nodes:
              Enum.reduce(real, Map.delete(nodes, id), fn node, acc ->
                new = Map.fetch!(names, node.id)
                Map.put(acc, new, %{node | id: new})
              end),
            edges: dissolve(all)
        }

        {:ok, Library.put(library, outer), Enum.sort(Map.values(names))}

      _ ->
        error(:not_a_graph, "#{id} is not a box that holds a graph")
    end
  end

  # An input marker's only port is its output, and the other way about; the
  # junction it stands for is the box's input, or output, of the same name.
  defp port_side("out"), do: :in
  defp port_side("in"), do: :out

  # Join every wire into a junction to every wire out of it, until none is left.
  defp dissolve(edges) do
    case Enum.find(edges, &(junction?(&1.from) or junction?(&1.to))) do
      nil ->
        edges

      %Edge{} = edge ->
        junction = if junction?(edge.to), do: edge.to, else: edge.from
        {into, rest} = Enum.split_with(edges, &(&1.to == junction))
        {out_of, rest} = Enum.split_with(rest, &(&1.from == junction))
        dissolve(rest ++ for(a <- into, b <- out_of, do: %{b | from: a.from}))
    end
  end

  defp junction?({:junction, _, _}), do: true
  defp junction?(_), do: false

  # ── helpers ─────────────────────────────────────────────────────────────

  defp fetch(%Library{graphs: graphs}, name), do: Map.fetch!(graphs, name)
  defp change(library, name, fun), do: Library.put(library, fun.(fetch(library, name)))
  defp error(code, message), do: {:error, Diagnostic.new(code, message)}

  @doc "`name`, or `name 2`, `name 3`... whichever is first not in `taken`."
  def fresh(name, taken) do
    if name in taken do
      Stream.iterate(2, &(&1 + 1))
      |> Enum.find_value(&if("#{name} #{&1}" not in taken, do: "#{name} #{&1}"))
    else
      name
    end
  end
end
