defmodule Rubedo.Core.Validate do
  @moduledoc """
  Say what is wrong with a plan before any of it runs.

  The checks:

    * every box's config is one its kind accepts
    * every wire starts on an output port and ends on an input port that
      the box has
    * no input port has more than one wire on it, unless the port says it
      merges. Two wires into one port means messages arrive in an order
      nobody chose, and that should be something you can see in the picture.
    * every loop passes through a box that may break one

  And of a library, graph by graph (`graphs/1`):

    * no wire joins an output to an input that cannot take what it sends
    * a graph whose ports are pinned still has exactly those ports
  """

  alias Rubedo.Core.{Diagnostic, Edge, Graph, Kind, Library, Node, Plan, Type}

  @spec plan(Plan.t()) :: :ok | {:error, [Diagnostic.t()]}
  def plan(%Plan{} = plan) do
    {ports, problems} = ports(plan)

    problems =
      problems ++ wires(plan, ports) ++ fan_in(plan, ports) ++ loops(plan, ports)

    case problems do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  @doc "What is wrong with the graphs of a library, each taken by itself."
  @spec graphs(Library.t()) :: :ok | {:error, [Diagnostic.t()]}
  def graphs(%Library{graphs: graphs} = library) do
    problems =
      Enum.flat_map(Enum.sort(graphs), fn {_name, graph} ->
        drift(graph) ++ types(library, graph)
      end)

    case problems do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  defp drift(%Graph{pinned: nil}), do: []

  defp drift(%Graph{pinned: pinned, name: name} = graph) do
    case Graph.ports(graph) do
      ^pinned ->
        []

      now ->
        show = fn %{in: ins, out: outs} ->
          side = fn ports -> Enum.map_join(ports, ", ", &"#{&1.name}: #{&1.type}") end
          "in (#{side.(ins)}) out (#{side.(outs)})"
        end

        message =
          "#{name} promises the ports #{show.(pinned)} and now has #{show.(now)}. " <>
            "Put the ports back, or pin it again to change the promise."

        [Diagnostic.new(:interface_drift, message, [name])]
    end
  end

  defp types(library, %Graph{name: name, edges: edges} = graph) do
    Enum.flat_map(edges, fn %Edge{from: {from, out}, to: {to, into}} ->
      with {:ok, sends} <- port_type(library, graph, from, :out, out),
           {:ok, takes} <- port_type(library, graph, to, :in, into),
           :refused <- Type.verdict(sends, takes) do
        message =
          "#{from}.#{out} sends #{sends} and #{to}.#{into} takes #{takes}. Nothing is converted on a wire."

        [Diagnostic.new(:type_mismatch, message, [name, from])]
      else
        _ -> []
      end
    end)
  end

  @doc "What a port of a box in `graph` carries, when the box and the port can be found."
  @spec port_type(Library.t(), Graph.t(), binary, :in | :out, binary) :: {:ok, Type.t()} | :error
  def port_type(%Library{} = library, %Graph{nodes: nodes}, id, side, port) do
    with %{^id => %Node{kind: kind, config: config}} <- nodes,
         {:ok, ports} <- box_ports(library, kind, config),
         %{} = spec <- Enum.find(ports[side], &(&1.name == port)) do
      {:ok, Type.of(spec)}
    else
      _ -> :error
    end
  end

  @doc "The ports of a box of this kind and config, when the kind is known and takes the config."
  def box_ports(%Library{} = library, kind, config) do
    case Library.resolve(library, kind) do
      {:graph, %Graph{pinned: nil} = inner} ->
        {:ok, Graph.ports(inner)}

      {:graph, %Graph{pinned: pinned}} ->
        {:ok, pinned}

      {:kind, module} ->
        if Kind.check(module, config) == :ok, do: {:ok, module.ports(config)}, else: :error

      :unknown ->
        :error
    end
  end

  # The ports of every box whose config is acceptable.
  defp ports(%Plan{instances: instances}) do
    Enum.reduce(Enum.sort(instances), {%{}, []}, fn {path, instance}, {ports, problems} ->
      case Kind.check(instance.module, instance.config) do
        :ok ->
          {Map.put(ports, path, instance.module.ports(instance.config)), problems}

        {:error, message} when is_binary(message) ->
          {ports, problems ++ [Diagnostic.new(:bad_config, message, path)]}
      end
    end)
  end

  defp wires(%Plan{edges: edges}, ports) do
    Enum.flat_map(edges, fn %Edge{from: {from, out}, to: {to, into}} ->
      missing(ports, from, :out, out) ++ missing(ports, to, :in, into)
    end)
  end

  defp missing(ports, path, side, name) do
    case ports do
      %{^path => spec} ->
        names = Enum.map(spec[side], & &1.name)
        names = if side == :out, do: [Kind.fail_port() | names], else: names

        if name in names do
          []
        else
          what = if side == :out, do: "output", else: "input"

          [
            Diagnostic.new(
              :unknown_port,
              "the box has no #{what} port named #{inspect(name)}",
              {path, name}
            )
          ]
        end

      # its config was refused, and that has been said
      _ ->
        []
    end
  end

  defp fan_in(%Plan{edges: edges}, ports) do
    edges
    |> Enum.group_by(& &1.to)
    |> Enum.sort()
    |> Enum.flat_map(fn
      {{path, name} = to, [_, _ | _] = wires} ->
        if merges?(ports, path, name) do
          []
        else
          message =
            "#{length(wires)} wires end on the input #{inspect(name)}, which does not merge. " <>
              "Join them with a merge box, so the order they arrive in is something you chose."

          [Diagnostic.new(:fan_in, message, to)]
        end

      _ ->
        []
    end)
  end

  defp merges?(ports, path, name) do
    case ports do
      %{^path => %{in: ins}} -> Enum.any?(ins, &(&1.name == name and Map.get(&1, :merge, false)))
      _ -> true
    end
  end

  # A loop is refused unless it passes through a breaker, so look for loops
  # among the boxes that are not breakers.
  defp loops(%Plan{instances: instances, edges: edges}, ports) do
    solid =
      for {path, instance} <- instances,
          is_map_key(ports, path),
          not Kind.breaker?(instance.module, instance.config),
          into: MapSet.new(),
          do: path

    next =
      for %Edge{from: {from, _}, to: {to, _}} <- edges,
          from in solid and to in solid,
          reduce: %{} do
        acc -> Map.update(acc, from, [to], &[to | &1])
      end

    case find_loop(Enum.sort(solid), next, MapSet.new()) do
      nil ->
        []

      loop ->
        message =
          "these boxes feed each other in a loop with nothing to break it: " <>
            Enum.map_join(loop, " -> ", &Enum.join(&1, "/")) <>
            ". Put a delay box on the loop."

        [Diagnostic.new(:loop, message, loop)]
    end
  end

  defp find_loop([], _next, _done), do: nil

  defp find_loop([start | rest], next, done) do
    if start in done do
      find_loop(rest, next, done)
    else
      case walk(start, next, [], done) do
        {:loop, loop} -> loop
        {:done, done} -> find_loop(rest, next, done)
      end
    end
  end

  # Depth first, keeping the trail from the start; meeting a box that is on
  # the trail is a loop.
  defp walk(at, next, trail, done) do
    cond do
      at in trail ->
        {:loop, [at | Enum.reverse(Enum.take_while(trail, &(&1 != at)))] ++ [at]}

      at in done ->
        {:done, done}

      true ->
        result =
          Enum.reduce_while(Enum.sort(Map.get(next, at, [])), {:done, done}, fn to, {:done, done} ->
            case walk(to, next, [at | trail], done) do
              {:loop, _} = found -> {:halt, found}
              {:done, done} -> {:cont, {:done, done}}
            end
          end)

        case result do
          {:loop, _} = found -> found
          {:done, done} -> {:done, MapSet.put(done, at)}
        end
    end
  end
end
