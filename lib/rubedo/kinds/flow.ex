defmodule Rubedo.Kinds.Merge do
  @moduledoc """
  Joins several wires into one, in the order the messages happen to arrive.

  This is the one box whose input takes more than one wire, so wherever
  arrival order is left to chance there is a merge box to show it.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [%{name: "in", merge: true}], out: [%{name: "out"}]}

  @impl true
  def init(_config, _context), do: {:ok, [], nil}

  @impl true
  def handle("in", payload, state), do: {:ok, [{:emit, "out", payload}], state}
end

defmodule Rubedo.Kinds.Delay do
  @moduledoc """
  Holds each message for `ms` milliseconds: `{"ms": 100}`.

  A delay may sit on a loop. It is what gives a loop a first message and
  keeps one turn of it apart from the next.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: [%{name: "out"}]}

  @impl true
  def breaker?(_config), do: true

  @impl true
  def check(%{"ms" => ms}) when is_integer(ms) and ms >= 0, do: :ok
  def check(_), do: {:error, ~s(delay is {"ms": a whole number of milliseconds})}

  @impl true
  def init(%{"ms" => ms}, _context), do: {:ok, [], %{ms: ms, next: 0, held: %{}}}

  @impl true
  def handle("in", payload, %{ms: ms, next: n, held: held} = state) do
    {:ok, [{:timer, {:release, n}, ms}], %{state | next: n + 1, held: Map.put(held, n, payload)}}
  end

  @impl true
  def handle_timer({:release, n}, %{held: held} = state) do
    {payload, held} = Map.pop!(held, n)
    {:ok, [{:emit, "out", payload}], %{state | held: held}}
  end
end

defmodule Rubedo.Kinds.Sleep do
  @moduledoc """
  Takes `ms` milliseconds over each message, then passes it on: `{"ms": 50}`.

  Unlike a delay it does one at a time, so it is a box that is slow. Put one
  after something fast to watch the wire between them fill and the fast box
  wait.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: [%{name: "out"}]}

  @impl true
  def check(%{"ms" => ms}) when is_integer(ms) and ms >= 0, do: :ok
  def check(_), do: {:error, ~s(sleep is {"ms": a whole number of milliseconds})}

  @impl true
  def init(%{"ms" => ms}, _context), do: {:ok, [], ms}

  @impl true
  def handle("in", payload, ms) do
    Process.sleep(ms)
    {:ok, [{:emit, "out", payload}], ms}
  end
end

defmodule Rubedo.Kinds.Collect do
  @moduledoc """
  Keeps what arrives, newest first, up to `keep` messages (100 unless told
  otherwise).
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: []}

  @impl true
  def check(%{"keep" => keep}) when not (is_integer(keep) and keep > 0),
    do: {:error, "keep is a whole number above zero"}

  def check(_), do: :ok

  @impl true
  def init(config, _context) do
    keep =
      case config do
        %{"keep" => keep} -> keep
        _ -> 100
      end

    {:ok, [], %{keep: keep, seen: []}}
  end

  @impl true
  def handle("in", payload, %{keep: keep, seen: seen} = state) do
    {:ok, [], %{state | seen: Enum.take([payload | seen], keep)}}
  end
end

defmodule Rubedo.Kinds.Fragile do
  @moduledoc """
  Passes every message on, except one it cannot survive:
  `{"crash_on": 3}`.

  It is here to show what a crash looks like: the box dies, its supervisor
  starts it again with nothing remembered, and the rest of the graph carries
  on.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: [%{name: "out"}]}

  @impl true
  def check(%{"crash_on" => _}), do: :ok
  def check(_), do: {:error, ~s(fragile is {"crash_on": the message it crashes on})}

  @impl true
  def init(%{"crash_on" => fatal}, _context), do: {:ok, [], fatal}

  @impl true
  def handle("in", payload, fatal) when payload != fatal do
    {:ok, [{:emit, "out", payload}], fatal}
  end
end
