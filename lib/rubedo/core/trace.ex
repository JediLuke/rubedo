defmodule Rubedo.Core.Trace do
  @moduledoc """
  Questions asked of what a run did.

  The events of a run (`Rubedo.Runtime.Events`) say which message caused
  which. From them:

    * `why/2` — where a message came from: its causes, back to the first
    * `why_not/4` — why nothing reached a box that was expected to hear:
      how far each message got and what became of it there

  `why_not/4` needs to be told what was expected (from where, to where).
  With no expectation there is nothing to explain: most boxes hear nothing
  from most others, and that is how the graph was drawn.
  """

  alias Rubedo.Core.{Envelope, Plan}

  @type event :: {non_neg_integer, tuple}

  @doc """
  The chain of messages that led to the newest message emitted on `port`,
  newest first: `[%{from: {path, port}, payload: term, id: id}]`. Empty when
  the port has emitted nothing.
  """
  @spec why([event], {Plan.path(), binary}) :: [map]
  def why(events, port) do
    emits = emits(events)

    newest =
      Enum.find_value(Enum.reverse(events), fn
        {_at, {:emit, %Envelope{from: ^port, id: id}, _payload}} -> id
        _ -> nil
      end)

    chain(emits, newest)
  end

  defp chain(_emits, nil), do: []

  defp chain(emits, id) do
    case emits do
      %{^id => {envelope, payload}} ->
        [
          %{from: envelope.from, payload: payload, id: id}
          | chain(emits, List.first(envelope.parents))
        ]

      # older than what the recorder kept
      _ ->
        []
    end
  end

  defp emits(events) do
    for {_at, {:emit, %Envelope{id: id} = envelope, payload}} <- events,
        into: %{},
        do: {id, {envelope, payload}}
  end

  @doc """
  For each message `from` began, how far towards `to` it got.

      %{reached: 0, of: 3, wired: true,
        stopped: [%{root: id, payload: 4, at: ["evens"], because: :went_elsewhere, detail: "left on rejected"}]}

  `because` is one of:

    * `:went_elsewhere` — a box on the way took it and sent what came of it
      out of a port that does not lead to `to`
    * `:swallowed` — a box on the way took it and emitted nothing
    * `:crashed` — a box on the way died with it in hand
    * `:dropped`, `:lost` — a full wire threw it away; the far end was down
    * `:in_flight` — it was sent and has not been taken yet

  `wired: false` means no path of wires leads from `from` to `to` at all.
  """
  @spec why_not([event], Plan.t(), Plan.path(), Plan.path()) :: map
  def why_not(events, %Plan{} = plan, from, to) do
    leads = leads_to(plan, to)
    emits = emits(events)

    children =
      Enum.reduce(emits, %{}, fn {id, {envelope, _}}, acc ->
        Enum.reduce(envelope.parents, acc, fn parent, acc ->
          Map.update(acc, parent, [id], &[id | &1])
        end)
      end)

    delivered =
      for {_at, {:deliver, path, _port, %Envelope{id: id}, _payload}} <- events, reduce: %{} do
        acc -> Map.update(acc, id, [path], &[path | &1])
      end

    fate = fates(events)
    wired = MapSet.new(plan.edges, & &1.from)
    roots = for {id, {%Envelope{from: {^from, _}, parents: []}, _}} <- emits, do: id

    outcomes =
      for root <- Enum.sort(roots) do
        {root,
         follow(root, %{
           emits: emits,
           children: children,
           delivered: delivered,
           fate: fate,
           leads: leads,
           to: to,
           wired: wired
         })}
      end

    %{
      wired: from in leads,
      of: length(outcomes),
      reached: Enum.count(outcomes, fn {_root, outcome} -> outcome == :reached end),
      stopped:
        for {root, {:stopped, at, because, detail}} <- outcomes do
          {_envelope, payload} = Map.fetch!(emits, root)
          %{root: root, payload: payload, at: at, because: because, detail: detail}
        end
    }
  end

  # every box from which some path of wires leads to `to`, and `to` itself
  defp leads_to(%Plan{edges: edges}, to) do
    back = Enum.group_by(edges, fn e -> elem(e.to, 0) end, fn e -> elem(e.from, 0) end)
    walk_back([to], MapSet.new([to]), back)
  end

  defp walk_back([], seen, _back), do: seen

  defp walk_back([at | rest], seen, back) do
    new = for from <- Map.get(back, at, []), from not in seen, uniq: true, do: from
    walk_back(rest ++ new, Enum.into(new, seen), back)
  end

  defp fates(events) do
    Enum.reduce(events, %{}, fn
      {_at, {:dropped, {_from, {to, _}}, %Envelope{id: id}}}, acc ->
        Map.put(acc, id, {:dropped, to})

      {_at, {:lost, {_from, {to, _}}, %Envelope{id: id}}}, acc ->
        Map.put(acc, id, {:lost, to})

      {_at, {:crashed, path, reason, {:data, _, _, _, _, %Envelope{id: id}, _}}}, acc ->
        Map.put(acc, id, {:crashed, path, reason})

      _, acc ->
        acc
    end)
  end

  # Follow one message forward. It reached `to` if it, or anything it
  # caused, was delivered there. Otherwise say where the furthest of its
  # line stopped.
  defp follow(id, ctx) do
    {envelope, _payload} = Map.fetch!(ctx.emits, id)
    {emitter, port} = envelope.from
    takers = Map.get(ctx.delivered, id, [])
    kids = Map.get(ctx.children, id, [])

    cond do
      ctx.to in takers ->
        :reached

      match?({:crashed, _, _}, ctx.fate[id]) ->
        {:crashed, path, reason} = ctx.fate[id]
        {:stopped, path, :crashed, reason}

      match?({kind, _} when kind in [:dropped, :lost], ctx.fate[id]) and takers == [] ->
        {kind, at} = ctx.fate[id]
        {:stopped, at, kind, "on the wire into #{Enum.join(at, "/")}"}

      takers == [] and {emitter, port} not in ctx.wired ->
        {:stopped, emitter, :went_elsewhere, "left on #{port}, which nothing is wired to"}

      takers == [] ->
        {:stopped, emitter, :in_flight, "sent on #{port} and not taken yet"}

      # everything that took it is somewhere no wire leads on from towards `to`
      not Enum.any?(takers, &(&1 in ctx.leads)) ->
        {:stopped, emitter, :went_elsewhere, "left on #{port}, which is not wired towards it"}

      kids == [] ->
        {:stopped, Enum.find(takers, &(&1 in ctx.leads)), :swallowed, "took it and emitted nothing"}

      true ->
        outcomes = Enum.map(kids, &follow(&1, ctx))

        # one line that got there is enough; failing that, the line that
        # stopped somewhere that still led there says most
        Enum.find(outcomes, &(&1 == :reached)) ||
          Enum.find(outcomes, hd(outcomes), fn {:stopped, at, _, _} -> at in ctx.leads end)
    end
  end
end
