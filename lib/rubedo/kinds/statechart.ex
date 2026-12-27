defmodule Rubedo.Kinds.Statechart do
  @moduledoc """
  A machine that is in one state at a time and moves on events.

      {"initial": "idle",
       "transitions": [{"from": "idle", "on": "start", "to": "busy"},
                       {"from": "busy", "on": "done", "to": "idle"},
                       {"from": "busy", "on": "tick", "to": "busy", "after": 3, "then": "tired"}]}

  An event is a message on `event`: its name as text, or a map with the name
  under `"event"`. Each move puts the new state on `state`. An event the
  present state has no move for leaves on `ignored`, so that a machine that
  is sent something it was not drawn to handle says so.

  The states are those the transitions name. They are flat: a state does
  not hold other states.
  """
  @behaviour Rubedo.Core.Kind

  alias Rubedo.Core.Editor

  @impl true
  def ports(_config) do
    %{
      in: [%{name: "event", merge: true}],
      out: [%{name: "state", type: "text"}, %{name: "ignored"}]
    }
  end

  @impl true
  def check(%{"initial" => initial, "transitions" => transitions})
      when is_binary(initial) and is_list(transitions) do
    bad =
      Enum.find_index(
        transitions,
        &(not match?(
            %{"from" => f, "on" => o, "to" => t}
            when is_binary(f) and is_binary(o) and is_binary(t),
            &1
          ))
      )

    twice =
      transitions
      |> Enum.frequencies_by(&{&1["from"], &1["on"]})
      |> Enum.find(fn {_, n} -> n > 1 end)

    cond do
      bad -> {:error, ~s|transition #{bad + 1} is {"from": state, "on": event, "to": state}|}
      twice -> {:error, "#{elem(elem(twice, 0), 0)} has two moves on #{elem(elem(twice, 0), 1)}"}
      true -> :ok
    end
  end

  def check(_),
    do: {:error, ~s|a statechart is {"initial": state, "transitions": [{"from", "on", "to"}]}|}

  @impl true
  def init(%{"initial" => initial} = config, _context) do
    {:ok, [{:emit, "state", initial}], %{at: initial, moves: moves(config)}}
  end

  defp moves(%{"transitions" => transitions}),
    do: Map.new(transitions, &{{&1["from"], &1["on"]}, &1["to"]})

  # the machine stays where it is, if where it is still exists
  @impl true
  def migrate(_old, new, %{at: at}) do
    states = for %{"from" => from, "to" => to} <- new["transitions"], state <- [from, to], do: state
    at = if at in states, do: at, else: new["initial"]
    {:ok, %{at: at, moves: moves(new)}}
  end

  @impl true
  def handle("event", %{"event" => name}, state) when is_binary(name), do: move(name, state)
  def handle("event", name, state) when is_binary(name), do: move(name, state)

  defp move(event, %{at: at, moves: moves} = state) do
    case moves do
      %{{^at, ^event} => to} -> {:ok, [{:emit, "state", to}], %{state | at: to}}
      _ -> {:ok, [{:emit, "ignored", %{"event" => event, "state" => at}}], state}
    end
  end

  @impl true
  def editor(%{"initial" => initial, "transitions" => transitions}) do
    %{
      sections: [
        %{heading: "begins in", rows: [Editor.row("initial", ["initial"], initial)]},
        %{
          heading: "moves",
          rows:
            for({move, n} <- Enum.with_index(transitions)) do
              Editor.row(
                "#{move["from"]} --#{move["on"]}--> #{move["to"]}",
                ["transitions", n],
                move
              )
            end ++ [Editor.row("+", ["transitions", :new], nil)]
        }
      ]
    }
  end
end
