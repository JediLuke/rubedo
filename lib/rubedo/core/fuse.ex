defmodule Rubedo.Core.Fuse do
  @moduledoc """
  Runs of pure boxes, joined into one.

  A box that is `:pure` does nothing but turn each message into others. Two
  such boxes with a single wire between them, which is the only wire from
  that port and the only wire into the second box, need not be two
  processes with a queue between: the first can hand its messages straight
  to the second. A run of them becomes one instance of a kind that does
  what they did, in the order they did it, and puts on each of its output
  ports what the box that used to own the port would have.

  What changes is what can be seen: the wires inside a fused run carry
  nothing that can be watched, counted or stepped through, and a crash of
  one box of the run is a crash of the run. Fusing is for a graph that is
  to run fast, not one that is being worked on.

  The fused instance stands at the path of the first box of the run. Its
  ports are named `"<n>:<port>"`: the port `port` of the run's `n`th box.
  """

  alias Rubedo.Core.{Kind, Plan}

  @doc """
  `plan` with every run of pure boxes fused. `fused` is the kind module
  that runs one (it takes `%{members: [...], fail_wired: [...]}`).
  """
  @spec plan(Plan.t(), module) :: Plan.t()
  def plan(%Plan{instances: instances, edges: edges} = plan, fused) do
    chains = chains(plan)

    # where each fused box went: its path -> {the path of the head, its place in the run}
    place =
      for chain <- chains,
          {path, n} <- Enum.with_index(chain),
          into: %{},
          do: {path, {hd(chain), n}}

    links =
      for chain <- chains,
          [a, b] <- Enum.chunk_every(chain, 2, 1, :discard),
          into: %{},
          do: {a, link(edges, a, b)}

    inside = MapSet.new(Map.values(links))

    outer = Enum.reject(edges, &(&1 in inside))

    new_edges =
      for edge <- outer do
        %{edge | from: moved(edge.from, place), to: moved(edge.to, place)}
      end

    fused_instances =
      for [head | _] = chain <- chains, into: %{} do
        members =
          for {path, n} <- Enum.with_index(chain) do
            %{kind: kind, module: module, config: config} = Map.fetch!(instances, path)

            link =
              case links do
                %{^path => %{from: {_, out}, to: {_, into}}} -> {out, into}
                _ -> nil
              end

            %{n: n, path: path, kind: kind, module: module, config: config, link: link}
          end

        fail_wired =
          for %{from: {path, port}} <- outer,
              port == Kind.fail_port(),
              {^head, n} <- [Map.get(place, path)],
              uniq: true,
              do: n

        {head,
         %{
           kind: "fused",
           module: fused,
           config: %{members: members, fail_wired: Enum.sort(fail_wired)}
         }}
      end

    gone = for chain <- chains, path <- tl(chain), do: path

    %{
      plan
      | instances: instances |> Map.drop(gone) |> Map.merge(fused_instances),
        edges: Enum.sort_by(new_edges, &{&1.from, &1.to})
    }
  end

  defp moved({path, port}, place) do
    case place do
      %{^path => {head, n}} -> {head, "#{n}:#{port}"}
      _ -> {path, port}
    end
  end

  defp link(edges, a, b), do: Enum.find(edges, &match?(%{from: {^a, _}, to: {^b, _}}, &1))

  @doc "The runs of boxes that can be fused, each in the order messages pass through it."
  @spec chains(Plan.t()) :: [[Plan.path()]]
  def chains(%Plan{instances: instances, edges: edges}) do
    pure? = fn path ->
      %{module: module, config: config} = Map.fetch!(instances, path)
      Kind.effect(module, config) == :pure
    end

    leaving = Enum.frequencies_by(edges, & &1.from)
    entering = Enum.frequencies_by(edges, fn %{to: {path, _}} -> path end)

    next =
      for %{from: {a, _} = from, to: {b, _}} <- edges,
          a != b,
          Map.fetch!(leaving, from) == 1,
          Map.fetch!(entering, b) == 1,
          pure?.(a) and pure?.(b),
          reduce: %{} do
        # a box hands on to one box: where it has two such wires, the first
        next -> Map.put_new(next, a, b)
      end

    followers = MapSet.new(Map.values(next))

    for head <- Enum.sort(Map.keys(next)), head not in followers do
      Stream.unfold(head, fn
        nil -> nil
        path -> {path, Map.get(next, path)}
      end)
      |> Enum.to_list()
    end
  end
end
